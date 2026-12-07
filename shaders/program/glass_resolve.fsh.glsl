// Resolve windows after the native river, atmosphere and translucent scene.
// Empty pixels copy through; they perform no optical or secondary scene query.
#define WL_RAW_RASTER_READ
#define RT_WATER_MATCH_LIGHTING
#define GLASS_REFLECTION_PASS
#define SIMPLE_VARYING in
/* RENDERTARGETS: 0 */
layout(location=0) out vec4 result;
#include "/lib/water/river_trace.glsl"
#include "/lib/water_interface.glsl"
#include "/lib/atmosphere/fog_forward.glsl"
uniform sampler2D colortex0;
uniform sampler2D colortex7;
in vec3 vRiverScatter;
uniform sampler2D colortex4;
#include "/lib/atmosphere/volume_resolution.glsl"
#include "/lib/water/water_shafts_filter.glsl"
#include "/lib/surface/transparency.glsl"
uniform sampler2D colortex8;
uniform sampler2D colortex10;
uniform sampler2D colortex11;
#if defined(IS_IRIS) && SIMPLE_DIMENSION == 0 && DEBUG_VIEW == 0
flat in int vSnowLayerPresent;
#endif
uniform sampler2D depthtex0;
uniform sampler2D depthtex1;

// Reject foreground samples at the silhouette. World depth is sampled at the
// same texel as its radiance, so foliage and hands cannot be dragged over a pane.
void gatherGlassTap(sampler2D source, vec2 texel, vec4 plane, float weight,
                    bool worldOnly, inout vec4 sum) {
    ivec2 size = textureSize(source, 0);
    ivec2 p = ivec2(floor(texel));
    if (any(lessThan(p, ivec2(0))) || any(greaterThanEqual(p, size))) return;
    vec2 uv = (vec2(p) + 0.5) / vec2(size);
    vec3 line = waterSurfacePosition(uv, 1.0);
    float cosine = dot(plane.xyz, line);
    if (cosine >= -0.00001) return;
    float front = plane.w / cosine;
    float depth = worldOnly ? texelFetch(depthtex2, p, 0).r : texelFetch(depthtex1, p, 0).r;
    if (depth < 0.999999 && -screenToView(uv, depth).z <= front + max(0.002, front * 0.0002)) return;
    if (!worldOnly) {
        float nearest = texelFetch(depthtex0, p, 0).r;
        if (nearest < 0.999999 && -screenToView(uv, nearest).z < front - max(0.015, 0.001 * front)) return;
        vec4 water = texelFetch(colortex9, p, 0);
        if (water.a > 0.5 && water.b < front - 0.02) return;
    }
    sum += vec4(texelFetch(source, p, 0).rgb, 1.0) * weight;
}

// Bilinear footprints retain subpixel slab displacement at normal viewing
// distances. Wider roughness samples are filtered with the same depth test.
void gatherGlassFootprint(sampler2D source, vec2 texel, vec4 plane, float weight,
                          bool worldOnly, inout vec4 sum) {
    vec2 start = floor(texel - 0.5) + 0.5;
    vec2 f = texel - start;
    for (int i = 0; i < 4; ++i) {
        vec2 corner = vec2(i & 1, i >> 1);
        vec2 w = mix(1.0 - f, f, corner);
        float part = weight * w.x * w.y;
        if (part > 0.0001) gatherGlassTap(source, start + corner, plane, part, worldOnly, sum);
    }
}

vec3 glassBackdrop(sampler2D source, vec2 uv, vec2 offset, float blur,
                   vec4 plane, bool worldOnly, vec3 fallback) {
    vec2 dimensions = vec2(textureSize(source, 0));
    vec2 pixel = (uv + offset) * dimensions;
    if (blur <= 0.35 && length(offset * dimensions) < 0.001) return fallback;
    vec4 sum = vec4(0.0);
    gatherGlassFootprint(source, pixel, plane, 1.0, worldOnly, sum);
    if (blur > 0.35) {
        // Area samples span the lobe instead of repeating a few displaced
        // copies of the print behind a rough sheet. Hold the pattern fixed
        // between frames and normalize only the depth-supported samples.
        int count = blur < 2.0 ? 4 : 16;
        float fade = smoothstep(0.35, 1.0, blur);
        for (int i = 0; i < count; ++i) {
            float radius2 = (float(i) + 0.5) / float(count);
            float angle = 2.39996323 * float(i) + 0.371;
            vec2 tap = vec2(cos(angle), sin(angle)) * (blur * sqrt(radius2));
            gatherGlassFootprint(source, pixel + tap, plane, fade * exp(-2.0 * radius2), worldOnly, sum);
        }
    }
    return sum.a > 0.0001 ? sum.rgb / sum.a : fallback;
}

// Polished windows need one scene ray. For rough glass sample a small
// reflection cone against actual geometry so sky cannot blur through a wall.
vec3 windowReflection(vec3 origin, vec3 normal, vec3 ray, float sky,
                      float roughness, bool inWater, vec3 scatter) {
    vec3 world = normalize(mat3(gbufferModelViewInverse) * ray);
    // Orthonormal basis with a defined pole, attached to the world direction.
    float signZ = world.z >= 0.0 ? 1.0 : -1.0;
    float a = -1.0 / (signZ + world.z);
    float b = world.x * world.y * a;
    vec3 x = mat3(gbufferModelView) * vec3(1.0 + signZ * world.x * world.x * a, signZ * b, -signZ * world.x);
    vec3 y = mat3(gbufferModelView) * vec3(b, signZ + world.y * world.y * a, -world.y);
    float width = roughness * roughness;
    int count = width > 0.04 ? 5 : 1;
    vec3 sum = vec3(0.0);
    float total = 0.0;
    for (int i = 0; i < count; ++i) {
        float t = float(i) / float(count);
        float r = width * sqrt(t / max(1.0 - t, 0.01));
        float angle = float(i) * 2.39996323;
        vec3 sampleRay = normalize(ray + r * (x * cos(angle) + y * sin(angle)));
        float weight = i == 0 ? 1.0 : smoothstep(0.04, 0.12, width);
        if (dot(sampleRay, normal) <= 0.0 || weight <= 0.0) continue;
        sum += weight * riverTraceScene(colortex6, origin, sampleRay, sky, inWater, scatter);
        total += weight;
    }
    return sum / max(total, 1.0);
}

void resolveGlass() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec4 scene = texelFetch(colortex0, pixel, 0);
    result = scene;
    vec4 glass = texelFetch(colortex10, pixel, 0);
    if (glass.a < 0.5 || glass.b <= 0.0 || isEyeInWater > 1) return;
    vec2 size = vec2(textureSize(colortex0, 0));
    vec2 uv = gl_FragCoord.xy / size;
    vec4 surface = waterSurfaceAtPixel(colortex9, pixel);
    bool waterInFront = surface.a > 0.001 && surface.a < glass.b - max(0.005, 0.0004 * glass.b);
    // The underwater exit already traces the glass beyond the Snell window.
    if (isEyeInWater == 1 && waterInFront) return;
    float depth = texelFetch(depthtex1, pixel, 0).r;
    float opaqueZ = depth < 0.999999 ? -screenToView(uv, depth).z : far;
    if (opaqueZ < glass.b - max(0.003, 0.0003 * glass.b)) return;
    uint packedNormal = uint(glass.r);
    vec2 oct = vec2(packedNormal & 1023u, packedNormal >> 10u) / 1023.0;
    vec3 n = decodeNormal(oct);
    uint material = uint(glass.g);
    float roughness = float(material & 4095u) / 4095.0;
    float sky = float(material >> 12u) / 4095.0;
    vec3 position = waterSurfacePosition(uv, glass.b);
    vec3 incident = normalize(position);
    float waterBefore = waterInFront ? max(0.0, (glass.b - surface.a) / -incident.z) : 0.0;
    float waterLimit = far;
    if (waterInFront && imageLoad(colorimg1, pixel).g < 0.0) {
        // A window on the other side of a waterfall normally stands in air.
        vec3 entry = waterSurfacePosition(uv, surface.a);
        vec3 worldRay = mat3(gbufferModelViewInverse) * incident;
        waterLimit = riverSheetDistance(viewToWorld(entry) + fract(cameraPosition), worldRay);
    }
    bool submerged = isEyeInWater == 1 || (waterInFront && waterBefore < waterLimit);
    float eta = (submerged ? 1.333 : 1.0) / 1.5;
    vec3 inside = refract(incident, n, eta);
    vec4 optical = texelFetch(colortex8, pixel, 0);
    if (submerged) {
        float cosine = clamp(dot(-incident, n), 0.0, 1.0);
        float airCos = sqrt(1.0 - (1.0 - cosine * cosine) / 2.25);
        optical *= airCos / max(-dot(n, inside), 0.001);
    }
    float backZ = !waterInFront && surface.a > glass.b ? min(opaqueZ, surface.a) : opaqueZ;
    // The rear interface restores the incident direction. Only the in-glass
    // segment shifts the background; contact detail and distant sky stay put.
    float path = min(optical.a, max(0.0, (backZ - glass.b) / max(-inside.z, 0.001)));
    vec2 lateral = path * (inside.xy - incident.xy * (inside.z / incident.z));
    vec2 offset = 0.5 * vec2(gbufferProjection[0][0], gbufferProjection[1][1]) * lateral / max(backZ, near);
    float gap = clamp(1.0 - glass.b / max(backZ, near), 0.0, 1.0);
    float blur = min(18.0, 0.08 * roughness * roughness * viewHeight * gap);
    vec3 base = waterInFront ? texelFetch(colortex6, pixel, 0).rgb : scene.rgb;
    vec4 plane = vec4(n, dot(position, n));
    vec3 behind;
    if (waterInFront) {
        behind = glassBackdrop(colortex6, uv, offset, blur, plane, true, base);
    } else {
        behind = glassBackdrop(colortex0, uv, offset, blur, plane, false, base);
    }
    float f = waterDielectricFresnel(clamp(dot(-incident, n), 0.0, 1.0), eta);
    float reflectance = (2.0 * f / (1.0 + f)) * float(ENABLE_MATERIAL_REFLECTIONS) * MATERIAL_REFLECTION_STRENGTH;
    vec3 mediumLight = waterInFront ? texelFetch(colortex7, pixel, 0).rgb : vRiverScatter;
    vec3 reflection = vec3(0.0);
    if (reflectance > 0.0001) {
        vec3 direction = reflect(incident, n);
        reflection = windowReflection(position + n * 0.007, n, direction, sky, roughness, submerged,
                                      mediumLight);
    }
    if (isEyeInWater==1 && !waterInFront) {
        vec4 air=texelFetch(colortex7,pixel,0);
        if (air.a<=-1.0) {
            // Sum internal reflections in the measured parallel slab. At a
            // totally reflecting back face the transmitted radiance is zero.
            float rearF=clamp(-air.a-1.0,0.0,1.0);
            vec3 a=exp(-optical.rgb);
            vec3 denominator=max(1.0-f*rearF*a*a,vec3(.00001));
            vec3 transmission=(1.0-f)*(1.0-rearF)*a/denominator;
            vec3 reflectionWeight=f+(1.0-f)*(1.0-f)*rearF*a*a/denominator;
            vec3 atGlass=transmission*air.rgb+reflectionWeight*reflection;
            vec3 corrected=riverVolume(atGlass,vRiverScatter,length(position))+sampleWaterShafts(uv,length(position));
            float front=texelFetch(depthtex0,pixel,0).r;
            if (front<.999999 && -screenToView(uv,front).z<glass.b-.02)
                corrected=applyTransparentLayer(corrected,waterScreenLayer(uv));
            result=vec4(corrected,scene.a);
            return;
        }
    }
    vec3 frontTransfer = vec3(1.0);
    vec3 foregroundScatter = vec3(0.0);
    if (waterInFront) {
        // The reflected light starts at the pane. Only the background also
        // traverses the interval from pane to bed before meeting that interface.
        float toBed = min(max(0.0, (opaqueZ - glass.b) / -incident.z), max(waterLimit - waterBefore, 0.0));
        behind = riverVolume(behind, mediumLight, toBed);
        base = riverVolume(base, mediumLight, toBed);
        vec3 entry = waterSurfacePosition(uv, surface.a);
        float toPane = min(waterLimit, waterBefore);
        float fw = waterDielectricFresnel(abs(dot(incident, decodeNormal(surface.xy))), 1.0 / 1.333);
        frontTransfer = exp(-riverExtinction() * toPane) * (1.0 - fw * WATER_REFLECTION_STRENGTH)
                      * (1.0 - getFogFactor(length(entry)));
    } else if (isEyeInWater == 1) {
        // C0 already contains the eye-side medium. Its scattered radiance
        // must not acquire the glass dye when the pane is farther from the eye.
        foregroundScatter = riverVolume(vec3(0.0), mediumLight, length(position));
        reflection = riverVolume(reflection, mediumLight, length(position));
    } else {
        foregroundScatter = applyFog(vec3(0.0), length(position));
        reflection = applyFog(reflection, length(position));
    }
    vec3 colour = mix((behind - foregroundScatter) * exp(-optical.rgb) + foregroundScatter,
                      reflection, clamp(reflectance, 0.0, 1.0));
    vec3 correction = (colour - base) * frontTransfer;
    float frontDepth = texelFetch(depthtex0, pixel, 0).r;
    if (frontDepth < 0.999999 && -screenToView(uv, frontDepth).z < glass.b - 0.02)
        correction *= 1.0 - clamp(waterScreenLayer(uv).a, 0.0, 1.0);
    result = vec4(max(scene.rgb + correction, vec3(0.0)), scene.a);
}

void main() {
    resolveGlass();
#if DEBUG_VIEW == 0
    bool snowLayerPresent = true;
#if defined(IS_IRIS) && SIMPLE_DIMENSION == 0
    snowLayerPresent = vSnowLayerPresent != 0;
#endif
    if (snowLayerPresent && isEyeInWater == 0 && rainStrength > 0.001) {
        vec4 snow = texelFetch(colortex11, ivec2(gl_FragCoord.xy), 0);
        result.rgb = snow.rgb + result.rgb * (1.0 - snow.a);
    }
#endif
}
