#ifndef SIMPLE_CONVENTIONAL_GI_GLSL
#define SIMPLE_CONVENTIONAL_GI_GLSL
#if GI_QUALITY > 0
uniform sampler3D rtResolvedTex;

// Three hardware-filtered directional lobes preserve normal response. Half a
// texel of guard space prevents interpolation into the next packed direction.
vec3 giSurfaceIrradiance(vec3 viewPosition, vec3 normalView) {
    vec3 normal = normalize(mat3(gbufferModelViewInverse) * normalView);
    vec3 world = (gbufferModelViewInverse * vec4(viewPosition, 1.0)).xyz + cameraPosition;
    vec3 grid = (world + normal * 0.35 - floor(cameraPosition * 0.5) * 2.0) * 0.5 + vec3(16, 8, 16);
    vec3 shape = vec3(32, 16, 32);
    vec3 border = min(grid, shape - grid);
    float coverage = smoothstep(0.0, 1.0, min(border.x, min(border.y, border.z)));
    if (coverage == 0.0) return vec3(0.0);
    vec3 uv = clamp(grid, vec3(0.5), shape - 0.5) / shape;
    vec3 energy = vec3(0.0);
    for (int axis = 0; axis < 3; ++axis) {
        int face = axis * 2 + int(normal[axis] < 0.0);
        vec3 address = vec3(uv.xy, (uv.z + float(face)) / 6.0);
        energy += textureLod(rtResolvedTex, address, 0.0).rgb * normal[axis] * normal[axis];
    }
    return energy * GI_STRENGTH * coverage;
}
#endif
#endif
