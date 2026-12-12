#ifndef LUCULENT_WORLD_CACHE
#define LUCULENT_WORLD_CACHE
#include "/lib/rt/world_lights.glsl"
const uint wlContributionLimit = 6291456u;
#ifdef WL_RAW_RASTER_READ
// Read the writer's std430 storage in uint words. The raster stage
// exposes one unsized array to native program reflection.
layout(std430, binding = 6) readonly buffer WorldLightCacheRaster {
    uint wlCacheWords[];
};
uvec2 wlReadLobes(uint index) {
    uint first = 2u * index;
    return uvec2(wlCacheWords[first], wlCacheWords[first + 1u]);
}
uint wlReadFirstContribution(uint index) {
    return wlCacheWords[12582912u + index];
}
uvec4 wlReadHistory(uint index) {
    uint first = 14680064u + 4u * index;
    return uvec4(wlCacheWords[first], wlCacheWords[first + 1u], wlCacheWords[first + 2u], wlCacheWords[first + 3u]);
}
#else
layout(std430, binding = 6) buffer WorldLightCache {
    uvec2 wlLobes[6291456]; // six RGB half-float lobes per receiver
    uint wlFirstContribution[2097152];
    uvec4 wlHistory[1048576]; // world key, geometry signature, light signature, frame
    uint wlPreviousColour[1048576]; // visible level mask in the Nether, colour signature elsewhere
};
#define wlReadLobes(index) wlLobes[index]
#define wlReadFirstContribution(index) wlFirstContribution[index]
#define wlReadHistory(index) wlHistory[index]
#endif

vec3 wlUnpack(uvec2 v) {
    return vec3(unpackHalf2x16(v.x), unpackHalf2x16(v.y).x);
}
uvec2 wlPack(vec3 v) {
    return uvec2(packHalf2x16(v.xy), packHalf2x16(vec2(v.z, 0.0)));
}

// Ordinary opaque area-light visibility has only four nonzero values.
// Preserve the original half RGB in an additional word pair when glass
// changes those values. Light keys are reconstructed from receiver-relative
// integer offsets, which fit within the physical support of a level-15 lamp.
#ifdef WL_RAW_RASTER_READ
layout(std430, binding = 8) readonly buffer WorldLightVisibility {
#else
layout(std430, binding = 8) buffer WorldLightVisibility {
#endif
    uvec2 wlVisibilityNodes[];
};

// Both contribution banks fit in 24 link bits. An otherwise empty head can
// hold a scalar terminal directly; its next pointer is implicitly zero.
const uint wlInlineVisibility = 0x80000000u;
// Bits 0–23 hold the address. Bit 31 marks an inline tail and bit 30
// marks a link to a plane. Neither flag overlaps the 18-bit source hint.
const uint wlVisibilityNextMask = 0xc0ffffffu;
const uint wlVisibilitySlotValid = 0x10000000u;

// This bit is reserved on the root link only. It introduces an ordinary
// list, a second list for visibility replay, and two angular moment records.
const uint wlFieldRoot = 0x20000000u;
uint wlFieldIndex(uint root) {
    return (root & 0xffffffu) - 1u;
}

#if SIMPLE_DIMENSION == -1 && ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0
#define WL_PLANAR_VISIBILITY
#include "/lib/rt/planar_visibility.glsl"
#endif

uvec2 wlLoadVisibilityNode(uint link, out uint index) {
    if ((link & wlInlineVisibility) != 0u) {
        index = 0u;
        return uvec2(0u, link & ~wlInlineVisibility);
    }
    index = (link & 0xffffffu) - 1u;
    return wlVisibilityNodes[index];
}

uint wlVisibilityNext(uvec2 node) {
    return node.x & wlVisibilityNextMask;
}

uint wlVisibilitySlot(uvec2 node) {
    if ((node.x & wlVisibilitySlotValid) == 0u) return wlSourceCount;
    return ((node.x >> 24u) & 15u) | ((node.y >> 18u) << 4u);
}

// Shadow registration is rebuilt each frame. A copied slot may have moved,
// so the physical emitter key remains authoritative for every access.
uvec4 wlResolveVisibilitySource(uint hint, uint key, out uint slot) {
    if (hint < wlSourceCount) {
        uvec4 light = wlReadSources(hint);
        if (light.x == key) {
            slot = hint;
            return light;
        }
    }
    slot = wlFindSource(key);
    return slot < wlSourceCount ? wlReadSources(slot) : uvec4(0u);
}

ivec3 wlVisibilityCell(uvec2 node, ivec3 receiver) {
    uint bits = node.y;
    ivec3 delta = ivec3(bits & 31u, (bits >> 5u) & 31u, (bits >> 10u) & 31u) - 16;
    return receiver + delta;
}

uint wlVisibilityKey(uvec2 node, ivec3 receiver) {
    return wlKey(wlVisibilityCell(node, receiver));
}

uvec2 wlVisibilityValue(uint index, uint bits) {
    if ((bits & (1u << 17u)) != 0u) return wlVisibilityNodes[index + 1u];
    return wlPack(vec3(float(((bits >> 15u) & 3u) + 1u) * 0.25));
}

// A stored half is named by the lattice corner omitted from its triangle.
bool wlFaceContains(uint mask, vec2 uv) {
    return ((mask & 1u) != 0u && uv.x + uv.y >= 0.99999) ||
           ((mask & 8u) != 0u && uv.x + uv.y <= 1.00001) ||
           ((mask & 2u) != 0u && uv.y >= uv.x - 0.00001) || ((mask & 4u) != 0u && uv.x >= uv.y - 0.00001);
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

void wlGatherSurfaceSamples(vec3 world, vec3 normal, bool requireShading, out uvec4 receivers,
                            out vec4 weights) {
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
        // Keep the blocker mask separately, even for cells which needed no
        // illumination this frame. A hash slot can refer to a different cell
        // next frame, so only a current result may contribute radiance.
        receivers[i] = wlReceiverCount;
        if (receiver < wlReceiverCount) {
            uvec4 state = wlReadHistory(receiver);
            bool current = state.x == wlKey(cell) && (state.w & 0x7fffffffu) == uint(frameCounter);
            if (!requireShading || current)
                receivers[i] = receiver;
        }
        masks[i] = receiver < wlReceiverCount ? wlReadFaceMasks(receiver) : 0u;
    }
    uint wallA = (masks.y | masks.w) & (15u << uint(4 * a));
    uint wallB = (masks.z | masks.w) & (15u << uint(4 * b));
    if ((wallA | wallB) == 0u)
        return;
    int home = int(origin[a] >= 1.0) + 2 * int(origin[b] >= 1.0);
    ivec4 blockedAxes = ivec4(0);
    for (int i = 0; i < 4; ++i) {
        vec3 centre = vec3(0.5);
        centre[a] += float(i & 1);
        centre[b] += float(i >> 1);
        vec3 delta = centre - origin;
        int crossed = i ^ home;
        bool acrossA = (crossed & 1) != 0 && wallA != 0u
            && wlBlockedSample(origin, delta, ivec2(a, b), 1, masks);
        bool acrossB = (crossed & 2) != 0 && wallB != 0u
            && wlBlockedSample(origin, delta, ivec2(b, a), 2, masks);
        blockedAxes[i] = int(acrossA) | (int(acrossB) << 1);
    }

    // A floor redirects the vertical portion of the footprint. Keep its
    // horizontal interpolation so changing horizontal cells cannot produce
    // a visible stripe. Recheck the destination at a native wall corner.
    vec4 projected = vec4(0.0);
    for (int i = 0; i < 4; ++i) {
        int blocked = blockedAxes[i];
        int target = (i & ~blocked) | (home & blocked);
        if (blockedAxes[target] != 0) target = home;
        projected[target] += weights[i];
    }
    weights = projected;
}

void wlSurfaceSamples(vec3 world, vec3 normal, out uvec4 receivers, out vec4 weights) {
    wlGatherSurfaceSamples(world, normal, true, receivers, weights);
}

// Reconstruct diffuse irradiance from the six directional lobes at each tap.
vec3 wlIrradianceAtSamples(vec3 normal, uvec4 receivers, vec4 weights) {
    vec3 result = vec3(0.0);
    for (int i = 0; i < 4; ++i) {
        uint receiver = receivers[i];
        if (receiver >= wlReceiverCount || weights[i] == 0.0)
            continue;
        for (int k = 0; k < 3; ++k) {
            uint face = uint(2 * k + int(normal[k] < 0.0));
            result += weights[i] * normal[k] * normal[k] * wlUnpack(wlReadLobes(6u * receiver + face));
        }
    }
    return result;
}

vec3 wlSurface(vec3 world, vec3 normal) {
    uvec4 receivers;
    vec4 weights;
    wlSurfaceSamples(world, normal, receivers, weights);
    return wlIrradianceAtSamples(normal, receivers, weights);
}

#ifdef WL_TERRAIN_RECEIVER
// Diffuse, glossy and ambient shading of this raster fragment use the same
// side of its real face. Normal-map detail only steers the lighting lobes.
vec3 wlTerrainGeometricNormal;
uvec4 wlTerrainReceivers;
vec4 wlTerrainWeights;
vec3 wlTerrainIrradiance;

void wlPrepareTerrain(vec3 world, vec3 geometric, vec3 shaded) {
    wlTerrainGeometricNormal = geometric;
#ifdef WL_RECORD_TERRAIN_LIGHT
    if (wlDeferTerrain) {
        wlTerrainIrradiance = vec3(0.0);
        return;
    }
#endif
    wlSurfaceSamples(world, geometric, wlTerrainReceivers, wlTerrainWeights);
#if ENABLE_COLOURED_LIGHTING == 1
    wlTerrainIrradiance = wlIrradianceAtSamples(shaded, wlTerrainReceivers, wlTerrainWeights);
#endif
}
#endif
#endif
