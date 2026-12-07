#define LUCULENT_SURFACE_SHADOW_READER
#define WL_RAW_RASTER_READ
#define SIMPLE_VARYING in
layout(location=0) out vec4 fullOut0;
layout(location=1) out vec4 fullOut1;
layout(location=2) out vec4 fullOut2;
layout(location=3) out vec4 fullOut3;
layout(location=4) out vec4 fullOut4;
layout(location=5) out vec4 fullOut5;
/* Supply the sky before translucent blending, and preserve opaque HDR for water. */
layout(location=6) out vec4 glassFrontClear;
/* RENDERTARGETS: 6,0,1,2,15,8,10 */
uniform sampler2D colortex1;
/* The entire uncovered background shares one atmosphere and celestial model. */
#include "/lib/atmosphere/sky_background_deferred_surface.glsl"

/* 资源包驱动的通用不透明表面。材质贴图保持线性数据，颜色由调用者转为线性空间。 */
#include "/lib/surface/pbr_surface_forward.glsl"

/*
 * Single-scattering volumetric cloud integration with approximate multiple
 * scattering. Main sky clouds render at half resolution; reflections use fewer
 * samples. Empty regions skip lighting and dense rays terminate early. A finite
 * cylindrical horizon bounds grazing rays before any density/noise sampling.
 */
#include "/lib/atmosphere/clouds_deferred_surface.glsl"
#include "/lib/atmosphere/chunk_boundary.glsl"

/* 雨后地表薄水层。湿度控制积累与消退，连续噪声给出局部积水分布。
 * 法线、原生天光和已有地表高度共同限制范围，避免墙面、树叶与屋内地板积水。
 * 不改变世界几何；水膜使用镜面倒影、局部高光与雨滴波环。
 */
#include "/lib/core/wet_surface.glsl"
#include "/lib/reflections/puddle_reflection.glsl"
#include "/lib/reflections/solid_gloss.glsl"

uniform sampler2D colortex0;
uniform sampler2D colortex2;
uniform sampler2D colortex14;
uniform sampler2D depthtex0;
#if ENABLE_MATERIAL_REFLECTIONS == 1
const bool colortex0MipmapEnabled = false;
#endif

uniform sampler2D colortex15;
uniform sampler2D depthtex2;
#include "/lib/lighting/ambient_occlusion.glsl"
#include "/lib/rt/terrain_lighting_data.glsl"
uniform sampler2D colortex8;
uniform sampler2D colortex10;

#if GI_QUALITY > 0 && DEBUG_VIEW == 0
layout(rgba16f) uniform readonly image2D rtTerrainIndirectImage;
#endif

#if (ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0) && DEBUG_VIEW == 0
// Compose deferred terrain radiance before AO, sky and the reflected source
// are resolved. Recover the navigation-floor correction once for both terms.
vec3 wlTerrainLightCorrection(ivec2 pixel, out vec3 indirectCorrection, out vec3 terrainPlane) {
    WlLateTerrain p = wlReadTerrain(texelFetch(colortex8, pixel, 0), texelFetch(colortex10, pixel, 0));
    terrainPlane = p.geometric;
    vec3 local = vec3(0.0);
    vec3 environment = vec3(0.0);
    vec3 highlight = vec3(0.0);
#if ENABLE_COLOURED_LIGHTING == 1
    vec3 relative = (gbufferModelViewInverse * vec4(p.position, 1.0)).xyz;
    if (wlDeferTerrainLocal(relative)) {
        vec3 world = relative + cameraPosition;
        uvec4 receivers;
        vec4 weights;
        wlSurfaceSamples(world, p.geometric, receivers, weights);
        local = wlIrradianceAtSamples(p.normal, receivers, weights);
        vec3 diffuseCorrection;
        vec4 physical = texelFetch(colortex14, pixel, 0);
        SurfaceMaterial material;
        material.f0 = physical.rgb;
        material.roughness = materialDirectRoughness(physical.a);
        material.metallic = max(texelFetch(colortex2, pixel, 0).a, 0.0);
        vec3 view = normalize(mat3(gbufferModelViewInverse) * -p.position);
        bool reflective = ENABLE_MATERIAL_REFLECTIONS == 1 && MATERIAL_REFLECTION_STRENGTH > 0.0
            && max(physical.r, max(physical.g, physical.b)) > 0.0001;
        float anisotropy = MATERIAL_ANISOTROPY * (1.0 - material.roughness);
        highlight = wlGlossFromSamples(material, p.normal, p.tangent, view, world, anisotropy,
            receivers, weights, true, reflective, diffuseCorrection);
        local = max(local + diffuseCorrection, vec3(0.0));
        if (reflective) {
            float viewCosine = dot(p.normal, view);
            highlight *= MATERIAL_REFLECTION_STRENGTH * materialDirectGlossGain(material, viewCosine);
            material.roughness = max(physical.a, MATERIAL_GLOSS_ROUGHNESS);
            environment = local * materialSurfaceWeight(material, physical.a, viewCosine);
            environment *= MATERIAL_REFLECTION_STRENGTH;
        }
    }
#endif
    vec3 increase = local * (COLOURED_LIGHT_INTENSITY * p.localAo * surfaceDirectLightGain);
    float floorDirect = min(max(luma(increase), 0.0), p.floorValue);
    vec3 bounce = vec3(0.0);
#if GI_QUALITY > 0
    // localAo is the recorded 80% unoccluded mix. Recover the original AO
    // for the separate 50% mix of indirect diffuse lighting.
    float occlusion = clamp((p.localAo - 0.80) * 5.0, 0.0, 1.0);
    vec3 gi = imageLoad(rtTerrainIndirectImage, pixel).rgb * mix(occlusion, 1.0, 0.5);
    float floorGi = min(max(luma(gi), 0.0), p.floorValue - floorDirect);
    bounce = (gi - floorGi) * p.diffuse;
#endif
    vec3 localIndirect = environment - floorDirect * p.diffuse;
    float transmission = 1.0 - getFogFactor(length(p.position));
    indirectCorrection = localIndirect * transmission + bounce;
    return (increase * p.diffuse + highlight + localIndirect + bounce) * transmission;
}
#endif

// A thin wet patch shows the change of sky reflection where a drop tilts its
// film. The substrate is already shaded. This response needs no scene rays.
float dampFilmSkyWeight(vec3 incident, vec3 normal, vec3 reflection) {
    float cosine = clamp(dot(normal, -incident), 0.0, 1.0);
    float fresnel = 0.0204 + 0.9796 * pow(1.0 - cosine, 5.0);
    return fresnel * smoothstep(-0.12, 0.18, reflection.y);
}

void main() {
    // The terrain lighting inputs give way to the clear-glass optical layers.
    fullOut5 = vec4(0.0);
    glassFrontClear = vec4(0.0);
    vec2 uv = gl_FragCoord.xy / vec2(viewWidth, viewHeight);
    float depth = texture(depthtex0, uv).r;
    vec4 opaque = texture(colortex0, uv);
    vec4 worldSource = texelFetch(colortex15, ivec2(gl_FragCoord.xy), 0);
    float preHandDepth = texelFetch(depthtex2, ivec2(gl_FragCoord.xy), 0).r;
    bool viewmodel = depth != preHandDepth;
    float ambientVisibility = 1.0;
    vec3 indirectCorrection = vec3(0.0);
    vec3 terrainPlane = vec3(0.0);
#if (ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0) && DEBUG_VIEW == 0
    float baseTag = viewmodel ? worldSource.a : opaque.a;
    if (wlHasTerrainLight(baseTag)) {
        vec3 localDelta = wlTerrainLightCorrection(ivec2(gl_FragCoord.xy), indirectCorrection, terrainPlane);
        worldSource.rgb += localDelta;
        worldSource.a -= wlTerrainTagOffset;
        if (!viewmodel) {
            opaque.rgb += localDelta;
            opaque.a -= wlTerrainTagOffset;
        }
    }
#endif
#if SSAO_QUALITY > 0
    vec4 indirect = texelFetch(colortex4, ivec2(gl_FragCoord.xy), 0);
    indirect.rgb = max(indirect.rgb + indirectCorrection, vec3(0.0));
    if (preHandDepth < 0.999999 && indirect.a > 0.5
        && any(greaterThan(indirect.rgb, vec3(0.00001)))) {
        // The prepass measures obscurance on the geometric plane. Reuse the
        // terrain plane for the resolve so normal maps cannot split that plane.
        vec3 receiverNormal;
        if (dot(terrainPlane, terrainPlane) > 0.5) {
            receiverNormal = mat3(gbufferModelView) * terrainPlane;
        } else if (viewmodel) {
            receiverNormal = aoGeometricNormal(ivec2(gl_FragCoord.xy), screenToView(uv, preHandDepth));
        } else {
            receiverNormal = decodeNormal(texelFetch(colortex1, ivec2(gl_FragCoord.xy), 0).rg);
        }
        ambientVisibility = resolveAmbientVisibility(ivec2(gl_FragCoord.xy), preHandDepth,
            receiverNormal, max(0.0, indirect.a - 1.0));
        worldSource.rgb = applyAmbientOcclusion(worldSource.rgb, indirect.rgb, ambientVisibility);
        if (!viewmodel) {
            opaque.rgb = applyAmbientOcclusion(opaque.rgb, indirect.rgb, ambientVisibility);
        }
    }
#endif
    float sourceTag = viewmodel ? worldSource.a : opaque.a;
    // Source alpha packs coverage (bit 0) and cutout class (bit 1). It is not
    // a blend opacity: a leaf hole containing a wall keeps the wall's coverage.
    float cutout = !viewmodel && abs(texture(colortex1, uv).a - MAT_FOLIAGE) < 0.025 ? 2.0 : 0.0;
    // Preserve the existing opaque/cutout bands. Their fraction carries the
    // terrain plane for water intersections. Other draw types have no tag.
    bool aquatic = sourceTag >= 16.0 && sourceTag <= 22.0;
    bool rasterCutout = sourceTag >= 24.0 && sourceTag <= 30.0;
    float faceTag = rasterCutout ? sourceTag - 16.0 : (aquatic ? sourceTag - 8.0 : sourceTag);
    float face = faceTag >= 9.0 && faceTag <= 14.0 ? round(faceTag - 8.0) : 0.0;
    if (rasterCutout) cutout = 2.0;
    if (aquatic) cutout = 4.0;
    int crease = 0;
    if (face > 0.0) {
        ivec2 pixel = ivec2(gl_FragCoord.xy);
        ivec2 last = textureSize(colortex0, 0) - 1;
        const ivec2 offsets[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
        for (int i = 0; i < 4; ++i) {
            ivec2 neighbour = clamp(pixel + offsets[i], ivec2(0), last);
            float other = texelFetch(colortex0, neighbour, 0).a;
            if (other <= 1.0 && texelFetch(depthtex0, neighbour, 0).r != texelFetch(depthtex2, neighbour, 0).r) {
                other = texelFetch(colortex15, neighbour, 0).a;
            }
            if (wlHasTerrainLight(other)) other -= wlTerrainTagOffset;
            if (other >= 9.0 && other <= 14.0 && other != sourceTag) crease |= 1 << i;
        }
    }
    vec4 reflectionSource = preHandDepth < 0.999999
        ? vec4(opaque.rgb, 1.0 + cutout + (face * 16.0 + float(crease)) / 256.0) : vec4(0.0);
    // Preserve the exact view-facing plane of native sprites. Sparse depth
    // neighbours around a particle do not describe its raster plane.
    bool billboard = !viewmodel && abs(texture(colortex1, uv).a - MAT_BILLBOARD) < 0.002;
    if (billboard && preHandDepth < 0.999999) reflectionSource.a = 1.5;
    vec3 color = fillSkyBackground(opaque.rgb, uv, depth);
    vec3 drySpecularDelta = vec3(0.0);
    vec3 dryEnvironment = vec3(0.0);
    bool hasDryEnvironment = false;
#if ENABLE_MATERIAL_REFLECTIONS == 1
    // C14 contains LabPBR F0 and perceptual roughness for native terrain.
    if (!viewmodel && depth < 0.999999 && sourceTag >= 8.0 && sourceTag < 16.0) {
        vec4 physical = texelFetch(colortex14, ivec2(gl_FragCoord.xy), 0);
        float amount = solidGlossAmount(physical.a);
        if (amount > 0.0 && max(physical.r, max(physical.g, physical.b)) > 0.0) {
            vec3 position = screenToView(uv, depth);
            vec3 normal = decodeNormal(texelFetch(colortex1, ivec2(gl_FragCoord.xy), 0).rg);
            vec2 lm = texelFetch(colortex2, ivec2(gl_FragCoord.xy), 0).rg;
            vec3 worldNormal = normalize(mat3(gbufferModelViewInverse) * normal);
            SurfaceMaterial material;
            material.f0 = physical.rgb;
            material.roughness = max(physical.a, MATERIAL_GLOSS_ROUGHNESS);
            material.metallic = max(0.0, texelFetch(colortex2, ivec2(gl_FragCoord.xy), 0).a);
            vec3 weight = materialSurfaceWeight(material, physical.a, dot(normal, normalize(-position)))
                * amount * MATERIAL_REFLECTION_STRENGTH;
            vec3 environment = materialAmbientEnvironment(worldNormal, lm, position) * ambientVisibility;
            dryEnvironment = environment;
            hasDryEnvironment = true;
            float confidence;
            vec3 delta = solidGlossCorrection(colortex15, depthtex2, position, normal, physical.a,
                weight, environment, confidence) * (1.0 - getFogFactor(length(position)));
            drySpecularDelta = delta;
            color += delta;
            reflectionSource.rgb += delta;
        }
    }
#endif
    bool wetActive = ENABLE_RAIN_PUDDLES == 1 && weatherGroundWetness() * RAIN_PUDDLES_STRENGTH > 0.001;
    vec3 relative = vec3(0.0);
    float footprint = 0.0;
    if (wetActive) {
        relative = viewToWorld(screenToView(uv, min(depth, 0.99999)));
        footprint = max(length(dFdx(relative.xz)), length(dFdy(relative.xz)));
    }
    if (wetActive && !viewmodel && depth < 0.999999) {
        vec4 geometry = texture(colortex1, uv);
        if (abs(geometry.a - MAT_WET_GROUND) < 0.025) {
            vec3 normal = decodeNormal(geometry.rg);
            vec3 worldNormal = normalize(mat3(gbufferModelViewInverse) * normal);
            vec4 physical = texture(colortex14, uv);
            float surfaceCode = texelFetch(colortex2, ivec2(gl_FragCoord.xy), 0).a;
            float metallic = max(surfaceCode, 0.0);
            float porosity = clamp(-surfaceCode, 0.0, 1.0);
            vec2 wet = wetGroundCoverage(relative, worldNormal, geometry.b, porosity, footprint);
            color *= 1.0 - wet.x * mix(0.12, 0.24, porosity) - wet.y * 0.18;
            vec2 impactSlope = vec2(0.0);
            if (wet.x > 0.001 && PUDDLE_REFLECTION_STRENGTH > 0.0) {
                impactSlope = rainRippleSlope(atmosphereWorldXZ(relative.xz), frameTimeCounter, footprint);
                float film = wet.x * (1.0 - 0.85 * porosity) * (1.0 - smoothstep(0.015, 0.18, wet.y));
                if (film > 0.001 && dot(impactSlope, impactSlope) > 1e-9) {
                    vec3 incident = normalize(relative);
                    vec3 tilted = normalize(worldNormal + vec3(-impactSlope.x, 0.0, -impactSlope.y));
                    vec3 flatRay = reflect(incident, worldNormal);
                    vec3 tiltedRay = reflect(incident, tilted);
                    float weight = dampFilmSkyWeight(incident, tilted, tiltedRay)
                                 - dampFilmSkyWeight(incident, worldNormal, flatRay);
                    vec3 change = (skyAtmosphereRadiance(normalize(flatRay + tiltedRay)) - color) * weight;
                    color = max(color + change * (film * PUDDLE_REFLECTION_STRENGTH), vec3(0.0));
                }
            }
            if (wet.y > 0.015 && PUDDLE_REFLECTION_STRENGTH > 0.0) {
                vec3 position = screenToView(uv, depth);
                float coatingWeight = wet.y * PUDDLE_REFLECTION_STRENGTH
                    * (1.0 - getFogFactor(length(position)));
                // Fully fogged surfaces still retain the wet darkening. Their
                // coating has zero weight, so its reflection cannot contribute.
                if (coatingWeight > 0.0) {
                    vec3 view = normalize(-position);
                    vec2 lightmap = texture(colortex2, uv).rg;
                    vec3 oldEnvironment = vec3(0.0);
#if ENABLE_MATERIAL_REFLECTIONS == 1
                    SurfaceMaterial original;
                    original.f0 = physical.rgb;
                    original.roughness = max(physical.a, MATERIAL_GLOSS_ROUGHNESS);
                    original.metallic = metallic;
                    // Both layers refer to the same native receiver. Reuse
                    // its unweighted ambient lobe when dry gloss measured it.
                    vec3 substrateEnvironment = hasDryEnvironment ? dryEnvironment
                        : materialAmbientEnvironment(worldNormal, lightmap, position) * ambientVisibility;
                    oldEnvironment = substrateEnvironment
                        * materialSurfaceWeight(original, physical.a, dot(normal, view)) * MATERIAL_REFLECTION_STRENGTH;
#endif
                    SurfaceMaterial coating;
                    coating.f0 = vec3(0.025);
                    coating.roughness = 0.065;
                    coating.metallic = 0.0;
                    vec3 wetNormal = wetSurfaceNormal(normal, relative, wet.y, footprint, impactSlope);
                    float fresnel = 0.02 + 0.98 * pow(1.0 - max(dot(wetNormal, view), 0.0), 5.0);
                    vec3 mirror = puddleMirrorRadiance(colortex15, depthtex2, position, wetNormal);
                    vec3 tangent = mat3(gbufferModelView) * vec3(1.0, 0.0, 0.0);
                    vec3 direct = materialDirectSpecular(coating, wetNormal, position, lightmap, vec3(1.0))
                        + pbrLocalGloss(coating, wetNormal, tangent, position, 0.0);
                    vec3 substrate = max(color - max(oldEnvironment + drySpecularDelta, vec3(0.0)), vec3(0.0));
                    vec3 coated = substrate * (1.0 - fresnel) + mirror * fresnel + direct;
                    color = mix(color, coated, coatingWeight);
                }
            }
        }
    }
    // Glass writes depth. Filling its background afterwards would leave black
    // behind every nonzero-alpha texel, even though clear glass holes look fine.
    fullOut1 = vec4(color, 1.0);
    // Sheet transmission needs radiance even where no opaque receiver exists.
    // Keep alpha zero for sky so geometric traces continue to reject it.
    // The display colour retains the viewmodel. Optical sources use the
    // matching world colour, geometry tags and depth from before that layer.
    vec3 preHandColour = depth == preHandDepth ? color
        : fillSkyBackground(worldSource.rgb, uv, preHandDepth);
    fullOut4 = vec4(preHandColour, 1.0);
    if (depth != preHandDepth || preHandDepth >= 0.999999) {
        reflectionSource.rgb = preHandColour;
    }
    // 雾色差留到透明物与天气混合后统一修正，避免与 composite2 重复着色。
    // 常规路径的反射源已包含相机雾；同步其天空色，避免雨天倒影保留旧蓝雾。
    // 主画面仍在透明物与雨层合成后独立修正，不重复修改显示颜色。
    if (depth < 0.999999) {
        reflectionSource.rgb = correctSkyFog(reflectionSource.rgb, uv,
            length(screenToView(uv, depth)), 1.0);
    }
#if ENABLE_CHUNK_TRANSITION == 1
    if (isEyeInWater == 0 && preHandDepth < 0.999999) {
        // 使用手部前的真实接收面，倒影与透射保持同一加载边界外观。
        vec3 world = mat3(gbufferModelViewInverse) * screenToView(uv, preHandDepth);
        vec4 boundary = chunkBoundaryOverlay(normalize(world), length(world.xz));
        reflectionSource.rgb = reflectionSource.rgb * (1.0 - boundary.a) + boundary.rgb;
        fullOut4.rgb = fullOut4.rgb * (1.0 - boundary.a) + boundary.rgb;
    }
#endif
    fullOut0 = reflectionSource;
#if DEBUG_VIEW == 0
    // 反射已读完不透明 G-Buffer，清出水面参数与独立透明层的存储位置。
    fullOut2 = vec4(0.0);
    fullOut3 = vec4(0.0);
#else
    fullOut2 = texture(colortex1, uv);
    fullOut3 = texture(colortex2, uv);
#endif
}
