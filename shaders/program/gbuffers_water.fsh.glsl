#define WL_RAW_RASTER_READ
#define RT_TRANS_GI_FRAGMENT
#define SIMPLE_VARYING in
/* RENDERTARGETS: 0,1,2,9,7,8,10 */
layout(location=0) out vec4 fullOut0;
layout(location=1) out vec4 fullOut1;
layout(location=2) out vec4 fullOut2;
layout(location=3) out vec4 fullOut3;
layout(location=4) out vec4 fullOut4;

#include "/lib/surface/fragment_output_forward.glsl"
#include "/lib/atmosphere/fog_forward.glsl"
#include "/lib/weather/weather.glsl"
#include "/lib/weather/rain_ripples.glsl"
#include "/lib/water/river_waves.glsl"
#include "/lib/surface/material_lighting.glsl"
#include "/lib/surface/pbr_surface_water_forward.glsl"

// Glass keeps its normal LabPBR and glossy reflection path. River surfaces
// instead record their unmodified native fragment and incident radiance.
uniform sampler2D colortex6;
layout(binding=12) uniform sampler2D depthtex2;
#define RT_STREAM_FORWARD
#include "/lib/reflections/bsl_water_reflection.glsl"
#include "/lib/reflections/solid_gloss.glsl"
layout(rgba32ui) uniform writeonly uimage2D rtStreamImage;

// Sample the sun/moon visibility once on this face. The composite pass
// reuses that measurement for its direct highlight and focusing term.
float riverSolarVisibility(vec3 normalView, float sky, vec3 world) {
    if (sky <= 0.0) return 1.0;
    float shadow = sampleSoftDirectionalShadow(shadowtex1, vShadowClipPos, normalView, length(vViewPos));
    return shadow * cloudProjectedShadow(world, normalize(mat3(gbufferModelViewInverse) * getLightDirView()));
}

// Derive a tangent perturbation from a smooth gravity-wave field on top
// surfaces and from a downward travelling field on falls. Every face keeps
// its native raster position and its measured geometric normal at grazing.
#include "/lib/water/river_image_filter.glsl"
vec3 riverInterfaceNormal(vec3 geometric, vec3 relative, vec3 view, float footprint, bool flowing,
                          float rainExposure) {
    vec3 face = geometric;
    float top = smoothstep(0.25, 0.85, abs(face.y));
    if (abs(face.y) > 0.5) {
        if (face.y < 0.0) face = -face;
    } else {
        float axis = abs(face.x) > abs(face.z) ? face.x : face.z;
        if (axis < 0.0) face = -face;
    }
    vec3 p = mod(cameraPosition, 1024.0) + relative;
    vec2 slope;
    vec3 curvature;
    bool airMirror = isEyeInWater == 0 && abs(face.y) > 0.5;
    float distanceToEye = length(relative);
    float cosineToFace = abs(dot(face, view));
    float width = airMirror ? riverImageFootprint(footprint, distanceToEye) : footprint;
    riverWaveField(p.xz, frameTimeCounter, width, slope, curvature);
    if (top > 0.0 && rainExposure > 0.0) {
        float rainWidth = airMirror ? footprint * float(RT_OPTICS_STRIDE) : footprint;
        slope += rainRippleSlope(relative.xz + cameraPosition.xz, frameTimeCounter, rainWidth) * rainExposure;
    }
    vec3 gradient = vec3(slope.x, 0.0, slope.y) * top;
#if ENABLE_WATER_WAVES == 1
    if (flowing || top < 1.0) {
        gradient += riverCurrentGradient(p, frameTimeCounter, footprint);
    }
#endif
    vec3 tangent = gradient - face * dot(gradient, face);
    float orientation = dot(view, face) < 0.0 ? -1.0 : 1.0;
    vec3 base = orientation * face;
    vec3 tilt = -orientation * tangent;
    float cosine = max(dot(base, view), 0.0);
    if (airMirror) {
        tilt *= riverImageSlopeScale(distanceToEye, cosine);
        // A continuously bounded slope leaves the reflected ray on the air
        // side without collapsing many different crests onto the horizon.
        float bound = max(0.0001, 0.42 * cosine);
        tilt *= bound * inversesqrt(bound * bound + dot(tilt, tilt));
    }
    float limit = min(1.0, 0.4 * cosine / max(-dot(tilt, view), 0.0001));
    return normalize(base + tilt * limit);
}

// Record the medium's local source radiance, including world colour light
// and indirect illumination. The optical pass applies path transmission.
void writeRiver(vec4 texel, vec3 relative, vec3 face, float footprint, bool flowing, vec2 lm) {
    float coverage = texel.a * vColor.a;
    if (coverage <= 0.001) discard;
    vec3 view = normalize(mat3(gbufferModelViewInverse) * -vViewPos);
    float lightLevel = lightmapLevel(lm.y);
    vec3 normal = riverInterfaceNormal(face, relative, view, footprint, flowing,
                                       smoothstep(0.95, 0.995, lightLevel));
    vec3 normalView = mat3(gbufferModelView) * normal;
    bool openSurface = abs(face.y) > 0.5;
    vec3 litFace = openSurface && face.y < 0.0 ? -face : face;
    vec3 lightNormal = mat3(gbufferModelView) * litFace;
    float daylight = smoothstep(0.60, 0.96, lightLevel);
    float visibility = riverSolarVisibility(lightNormal, daylight, relative + cameraPosition);
    float direct = daylight * visibility;
    vec3 incident = surfaceAmbientAt(lm, 1.0, lightNormal, vViewPos);
#if SIMPLE_DIMENSION == 0
    incident += direct * 0.14 * (getSunLightColor() * max(dot(lightNormal, normalize(sunPosition)), 0.0)
                              + getMoonLightColor() * max(dot(lightNormal, normalize(moonPosition)), 0.0));
#endif
    vec3 biome = toLinearSpace(vColor.rgb);
    vec3 hue = biome / max(max(biome.r, biome.g), max(biome.b, 0.001));
    vec3 waterTint = mix(vec3(0.016, 0.058, 0.072), vec3(0.032, 0.100, 0.115), WATER_COLOR_LIGHTNESS);
    vec3 scatter = max(incident, vec3(0.0)) * waterTint * mix(vec3(1.0), hue, 0.18);
#if ENABLE_WATER_TEXTURE == 1
    scatter *= toLinearSpace(texel.rgb);
#endif
    writeGBuffers(scatter, normalView, lm, visibility, MAT_WATER, max(coverage * WATER_SURFACE_OPACITY, alphaTestRef));
    fullOut1 = vec4(smoothstep(0.02, 0.95, lightLevel), (openSurface ? 1.0 : -1.0) * (1.0 + direct), 0.0, 1.0);
    fullOut2 = vec4(0.0);
    fullOut3 = vec4(encodeNormal(normalView), max(-vViewPos.z, 0.0), 1.0);
    fullOut4 = vec4(scatter, 1.0);
}

#include "/lib/material/glass_raster.glsl"

void main() {
    glassOpticalDepth = vec4(0.0);
    glassFront = vec4(0.0);
    bool flowing = abs(vEntityId.x - 106.0) < 0.5;
    bool water = abs(vEntityId.x - 100.0) < 0.5 || flowing;
    vec3 geometricNormal = safeNormalize(vNormalView, vec3(0.0, 1.0, 0.0));
    vec2 lmCoord = prepareLightmapCoord(vLightmapCoord);
    int blockId = int(round(vEntityId.x));
    if (glassBlock(blockId)) {
        writeWindow(blockId, geometricNormal, lmCoord);
        return;
    }
    if (water) {
        vec3 relative = (gbufferModelViewInverse * vec4(vViewPos, 1.0)).xyz;
        vec3 dx = mat3(gbufferModelViewInverse) * dFdx(vViewPos);
        vec3 dy = mat3(gbufferModelViewInverse) * dFdy(vViewPos);
        vec3 nativeNormal = mat3(gbufferModelViewInverse) * geometricNormal;
        vec3 face = safeNormalize(cross(dx / max(length(dx), 1e-12), dy / max(length(dy), 1e-12)), nativeNormal);
        writeRiver(texture(gtexture, vTexCoord), relative, face, max(length(dx), length(dy)), flowing, lmCoord);
        return;
    }

    vec2 materialUv = pbrParallaxUv(vTexCoord, vViewPos, geometricNormal, vPbrTile);
    vec4 texel = texture(gtexture, materialUv);
    vec4 albedo = vec4(toLinearSpace(texel.rgb * vColor.rgb), texel.a * vColor.a);
    LabPbrMaterial pbr = readPbrSurface(albedo.rgb, materialUv);
    bool glass = max(max(pbr.f0.r, pbr.f0.g), pbr.f0.b) > 0.0001
        && ENABLE_MATERIAL_REFLECTIONS == 1 && MATERIAL_REFLECTION_STRENGTH > 0.0;
    if (!glass && (albedo.a <= 0.001 || albedo.a < alphaTestRef)) discard;
    vec3 normalView = pbrSurfaceNormal(geometricNormal, vViewPos, vTexCoord, pbr.tangentNormal);
    float directSky = smoothstep(0.60, 0.96, lightmapLevel(lmCoord.y));
    float shadow = riverSolarVisibility(normalView, directSky, viewToAbsoluteWorld(vViewPos));
    vec3 color;
    // 透明介质的底色保留原生alpha，反射/高光由下方独立光学层统一处理。
    vec3 view = safeNormalize(-vViewPos, normalView);
    vec3 tangent = pbrGlossTangent(normalView, vViewPos, vTexCoord);
    vec4 layer = transparentPbrLayer(pbr, normalView, tangent, vViewPos, view, lmCoord, shadow, albedo.a);
    color = layer.rgb;
    albedo.a = layer.a;
#if ENABLE_MATERIAL_REFLECTIONS == 1
    float roughness = sqrt(max(pbr.roughness, 0.0));
    float amount = solidGlossAmount(roughness);
    if (glass && amount > 0.0 && layer.a > 0.001) {
        SurfaceMaterial material = pbrBrdfMaterial(pbr);
        vec3 worldNormal = normalize(mat3(gbufferModelViewInverse) * normalView);
        vec3 environment = materialAmbientEnvironment(worldNormal, lmCoord, vViewPos);
        vec3 weight = materialSurfaceWeight(material, roughness, dot(normalView, view))
            * MATERIAL_REFLECTION_STRENGTH * amount;
        float confidence;
        float fog = getFogFactor(length(vViewPos));
        color += solidGlossCorrection(colortex6, depthtex2, vViewPos, normalView, roughness,
            weight, environment, confidence) * (1.0 - fog) / layer.a;
        float missing = max(weight.r, max(weight.g, weight.b)) * (1.0 - confidence) * (1.0 - fog);
        if (missing > 0.001 && pbr.metallic < 0.5) {
            imageStore(rtStreamImage, ivec2(gl_FragCoord.xy),
                uvec4(packUnorm2x16(encodeNormal(normalView)), (0x80000000u | packHalf2x16(vec2(-vViewPos.z, roughness))),
                    packHalf2x16(environment.rg), packHalf2x16(vec2(environment.b, missing))));
        }
    }
#endif
    writeGBuffers(color, normalView, lmCoord, shadow, MAT_SOLID, albedo.a);
    fullOut3 = vec4(0.0);
    fullOut4 = vec4(0.0);
#if DEBUG_VIEW == 0
    fullOut1 = vec4(0.0);
    fullOut2 = vec4(color * albedo.a, albedo.a);
#endif
}
