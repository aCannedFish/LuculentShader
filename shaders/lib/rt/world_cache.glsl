#ifndef LUCULENT_WORLD_CACHE
#define LUCULENT_WORLD_CACHE
#include "/lib/rt/world_faces.glsl"
const uint wlContributionLimit = 1048576u;
layout(std430, binding = 6) buffer WorldLightCache {
    uvec2 wlLobes[3145728]; // six RGB half-float lobes per receiver
    uint wlFirstContribution[1048576];
    uvec4 wlHistory[524288]; // world key, geometry signature, light signature, frame
    uvec4 wlContributions[]; // next, unique emitter, RGB transmission
};

vec3 wlUnpack(uvec2 v) {
    return vec3(unpackHalf2x16(v.x), unpackHalf2x16(v.y).x);
}
uvec2 wlPack(vec3 v) {
    return uvec2(packHalf2x16(v.xy), packHalf2x16(vec2(v.z, 0.0)));
}

// The four samples share a normal-axis cell. A tangent edge is crossed only
// when the native compact face at the actual interpolation ray is open.
bool wlBlockedSample(vec3 origin, vec3 delta, ivec2 axes, int bit, uvec4 masks) {
    int axis = axes.x;
    float t = (1.0 - origin[axis]) / delta[axis];
    vec3 crossing = origin + t * delta;
    int side = int(crossing[axes.y] >= 1.0);
    uint mask = (masks[bit + (3 - bit) * side] >> uint(4 * axis)) & 15u;
    crossing[axes.y] -= float(side);
    return wlFaceContains(mask,
                          clamp(vec2(crossing[(axis + 1) % 3], crossing[(axis + 2) % 3]), 0.0, 1.0));
}

void wlSurfaceSamples(vec3 world, vec3 normal, out uvec4 receivers, out vec4 weights) {
    vec3 magnitude = abs(normal);
    int axis = magnitude.x >= max(magnitude.y, magnitude.z) ? 0 : (magnitude.y >= magnitude.z ? 1 : 2);
    int a = (axis + 1) % 3;
    int b = (axis + 2) % 3;
    vec3 point = world + normal * 0.035;
    vec3 grid = point - 0.5;
    grid[axis] = floor(point[axis]);
    ivec3 base = ivec3(floor(grid));
    // Most four-tap footprints fit in one tile. Its absent light list proves
    // that all four radiance samples are zero, including in large unlit areas.
    ivec3 upper = base;
    upper[a]++;
    upper[b]++;
    ivec3 tile = base >> 3;
    if (all(equal(tile, upper >> 3)) && wlFindLit(tile, uint(frameCounter) & 1u) >= wlTileCount) {
        receivers = uvec4(wlReceiverCount);
        weights = vec4(0.0);
        return;
    }
    vec3 origin = point - vec3(base);
    vec2 f = fract(vec2(grid[a], grid[b]));
    weights = vec4(1.0 - f.x, f.x, 1.0 - f.x, f.x) * vec4(1.0 - f.y, 1.0 - f.y, f.y, f.y);
    uvec4 masks;
    for (int i = 0; i < 4; ++i) {
        ivec3 cell = base;
        cell[a] += i & 1;
        cell[b] += i >> 1;
        uint receiver = wlFindReceiver(cell);
        receivers[i] = receiver;
        masks[i] = receiver < wlReceiverCount ? wlFaceMasks[receiver] : 0u;
    }
    uint wallA = (masks.y | masks.w) & (15u << uint(4 * a));
    uint wallB = (masks.z | masks.w) & (15u << uint(4 * b));
    if ((wallA | wallB) == 0u)
        return;
    int home = int(origin[a] >= 1.0) + 2 * int(origin[b] >= 1.0);
    for (int i = 0; i < 4; ++i) {
        vec3 centre = vec3(0.5);
        centre[a] += float(i & 1);
        centre[b] += float(i >> 1);
        vec3 delta = centre - origin;
        int crossed = i ^ home;
        if (((crossed & 1) != 0 && wallA != 0u &&
             wlBlockedSample(origin, delta, ivec2(a, b), 1, masks)) ||
            ((crossed & 2) != 0 && wallB != 0u &&
             wlBlockedSample(origin, delta, ivec2(b, a), 2, masks))) {
            weights[home] += weights[i];
            weights[i] = 0.0;
        }
    }
}

// Reconstruct diffuse irradiance from the six directional lobes at each tap.
vec3 wlSurface(vec3 world, vec3 normal) {
    uvec4 receivers;
    vec4 weights;
    wlSurfaceSamples(world, normal, receivers, weights);
    vec3 result = vec3(0.0);
    for (int i = 0; i < 4; ++i) {
        uint receiver = receivers[i];
        if (receiver >= wlReceiverCount || weights[i] == 0.0)
            continue;
        for (int k = 0; k < 3; ++k) {
            uint face = uint(2 * k + int(normal[k] < 0.0));
            result += weights[i] * normal[k] * normal[k] * wlUnpack(wlLobes[6u * receiver + face]);
        }
    }
    return result;
}
#endif
