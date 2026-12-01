#ifndef SIMPLE_CONVENTIONAL_GI_GLSL
#define SIMPLE_CONVENTIONAL_GI_GLSL
#if GI_QUALITY > 0
#include "/lib/rt/probes.glsl"
#include "/lib/rt/trace.glsl"

// Reconstruct in the air cell on the receiver side of the actual surface.
// The cached native ray to each probe decides visibility before interpolation.
// A partial model can split its own cell; such receivers trace from the actual
// fragment so stair treads, cutouts and panes retain their geometry.
vec3 giSurfaceIrradiance(vec3 viewPosition, vec3 normalView) {
    vec3 normal = normalize(mat3(gbufferModelViewInverse) * normalView);
    vec3 position = (gbufferModelViewInverse * vec4(viewPosition, 1.0)).xyz + normal * 0.025;
    ivec3 cameraCell = ivec3(floor(cameraPosition));
    vec3 relative = position + fract(cameraPosition);
    ivec3 cell = cameraCell + ivec3(floor(relative));
    ivec3 first = (rtProbeBase(cameraCell) - rtProbeCount / 2) * 4 + 2;
    vec3 grid = vec3(cameraCell - first) + relative;
    vec3 border = min(grid, vec3(rtExtent) - grid);
    float coverage = smoothstep(0.0, 2.0, min(border.x, min(border.y, border.z)));
    if (coverage <= 0.0) return vec3(0.0);

    uvec4 record = rtProbeLinks[rtProbeLinkIndex(cell)];
    if (record.w != uint(frameCounter) + 1u) return vec3(0.0);
    ivec3 nativeCell = cell - lpvOrigin(cameraPosition);
    bool traceFromSurface = false;
    if (lpvVoxel(nativeCell) != 0u && !lpvFullCubeGeometry(nativeCell)) {
        vec3 toCentre = 0.5 - fract(relative);
        float d = length(toCentre);
        RtHit hit;
        traceFromSurface = d > 0.002
            && rtFirstHit(relative, toCentre / max(d, 0.002), d - 0.001, hit) != RT_CLEAR;
    }
    if (record.z == 0u && !traceFromSurface) return vec3(0.0);
    ivec3 base = rtProbeBase(cell);
    vec3 f = (vec3(cameraCell - (base * 4 + 2)) + relative) * 0.25;
    vec3 energy = vec3(0.0);
    float weightSum = 0.0;
    for (int i = 0; i < rtInterpolationCorners; ++i) {
        ivec3 corner = rtProbeCorner(i);
        ivec3 key = base + corner;
        int slot = rtProbeIndex(key);
        float visible = float((record.z >> uint(4 * i)) & 15u) / 15.0;
        vec3 transfer = vec3(visible);
        if (traceFromSurface) {
            if (!rtProbeValid(key, slot)) continue;
            vec3 delta = rtProbeRelative(key, slot, cameraCell) - relative;
            float d = length(delta);
            transfer = d <= 0.002 ? vec3(1.0) : rtVisibility(relative, delta / d, d - 0.001);
        }
        if (max(transfer.r, max(transfer.g, transfer.b)) <= 0.0) continue;
        vec3 weights = mix(1.0 - f, f, vec3(corner));
        float weight = weights.x * weights.y * weights.z;
        for (int axis = 0; axis < 3; ++axis) {
            float cosine2 = normal[axis] * normal[axis];
            if (cosine2 < 0.0001) continue;
            int face = axis * 2 + int(normal[axis] < 0.0);
            energy += weight * cosine2 * transfer * rtProbes[slot].energy[face].rgb;
        }
        weightSum += weight;
    }
    return energy * (GI_STRENGTH * coverage / max(weightSum, 0.05));
}
#endif
#endif
