// Build source lists and the sparse regions in which their light can reach a receiver.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_lights.glsl"
#include "/lib/rt/receiver_view.glsl"
#if SIMPLE_DIMENSION == -1 && ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0
#define WL_DENSE_GROUP_RANGE
#include "/lib/rt/dense_group_range.glsl"
#endif
layout(local_size_x = 128) in;
#ifdef WL_EXPAND
const ivec3 workGroups = ivec3(4096, 1, 1);
#else
const ivec3 workGroups = ivec3(2048, 1, 1);
#endif

#ifdef WL_EXPAND
// A receiver and every sampled point of the emitter lie inside this sphere.
// By convexity its shadow ray stays inside as well. For each 2×2 YZ strip
// solve the continuous X interval, keeping both bins on a tangent boundary.
uvec2 wlEmitterSupport(vec3 centre, float radius) {
    vec3 d = abs(centre - 4.0);
    vec3 nearest = max(d - 4.0, vec3(0.0));
    float r2 = radius * radius;
    if (dot(nearest, nearest) > r2) return uvec2(0u);
    if (dot(d + 4.0, d + 4.0) <= r2) return uvec2(~0u);
    uvec2 mask = uvec2(0u);
    for (int z = 0; z < 4; ++z) {
        float dz = max(abs(centre.z - float(2 * z + 1)) - 1.0, 0.0);
        for (int y = 0; y < 4; ++y) {
            float dy = max(abs(centre.y - float(2 * y + 1)) - 1.0, 0.0);
            float rest = r2 - dz * dz - dy * dy;
            if (rest < 0.0) continue;
            float dx = sqrt(rest) + 0.001;
            int first = max(int(floor((centre.x - dx) * 0.5)), 0);
            int last = min(int(floor((centre.x + dx) * 0.5)), 3);
            if (first > last) continue;
            uint row = ((2u << uint(last)) - 1u) & (15u << uint(first));
            mask[z >> 1] |= row << uint(4 * y + 16 * (z & 1));
        }
    }
    return mask;
}

// Eight four-block octants fit alongside a 16-bit source-tile slot. Keep
// the per-group support so a receiver need not visit unrelated emitters.
uint wlGroupOctants(uvec2 support, bool keepComplete) {
    uint octants = 0u;
    for (int i = 0; i < 4; ++i) {
        uint quarter = 0x00330033u << uint(2 * (i & 1) + 8 * (i >> 1));
        if ((support.x & quarter) != 0u) octants |= 1u << uint(i);
        if ((support.y & quarter) != 0u) octants |= 1u << uint(i + 4);
        // A completely supported octant can skip the bin-mask load.
        if (keepComplete) {
            if ((support.x & quarter) == quarter) octants |= 1u << uint(i + 8);
            if ((support.y & quarter) == quarter) octants |= 1u << uint(i + 12);
        }
    }
    return octants;
}
#endif

// Unordered lists enumerate every emitter. Hashing only indexes a world
// location; it never chooses which lamp wins at a receiver.
void main() {
    uint i = gl_GlobalInvocationID.x;
#ifndef WL_EXPAND
    if (i >= wlCounts[0])
        return;
    uint source = wlSourceList[i];
    ivec3 world = wlPosition(wlSources[source].x, ivec3(floor(cameraPosition)));
    world.y = int(wlSources[source].w);
    wlSourceHeight[source] = world.y;
    uint key = wlKey(world >> 3);
    uint hash = wlHash(key);
    uint slot = hash & (wlTileCount - 1u);
    for (uint n = 0u; n < wlProbeBudget(); ++n) {
        uint seen = atomicCompSwap(wlSourceTiles[slot].x, 0u, key);
        if (seen == 0u || seen == key) {
#ifdef WL_DENSE_GROUP_RANGE
            // All sampled endpoints lie inside their own native block.
            uvec3 bits = uvec3(1u) << (uvec3(world) & 7u);
            atomicOr(wlShadowBounds[slot].w, bits.x | (bits.y << 8u) | (bits.z << 16u));
            // A moved slot counts as a change. The ranking byte does not
            // enter the actual colour calculation.
            uvec2 old = wlPreviousSource[source];
            if (old.x != wlSources[source].x || ((old.y ^ wlSources[source].z) & 0xffffffu) != 0u)
                atomicOr(wlChangedLevels[slot].x, wlLevelBit(wlSources[source].y));
#endif
            uvec3 bounds = uvec3(wlSourceBounds[source], wlSourceBoundsZ[source]);
            uint anchor = wlHasCompactEmitter(bounds) ? wlEmitterAnchor[source] : 0u;
            atomicAdd(wlSourceHash[slot].y, wlHash(wlSources[source].x ^ (wlSources[source].z & 0xffffffu)));
            atomicAdd(wlSourceHash[slot].x, wlHash(wlSources[source].x ^
                                                 wlHash(wlSources[source].y) ^ wlHash(bounds.x) ^
                                                 wlHash(bounds.y + 1u) ^ wlHash(bounds.z + 2u) ^ wlHash(anchor)));
            wlSources[source].w = atomicExchange(wlSourceTiles[slot].y, source + 1u);
            if (seen == 0u)
                wlSourceTileList[atomicAdd(wlCounts[1], 1u)] = slot;
            return;
        }
        slot = (slot + wlProbeStride(hash)) & (wlTileCount - 1u);
    }
    atomicOr(wlCounts[7], 2u);
#else
    int lane = int(i & 7u);
    i >>= 3u;
    if (i >= wlCounts[1])
        return;
    uint sourceTile = wlSourceTileList[i];
    ivec3 tile = wlPosition(wlSourceTiles[sourceTile].x, ivec3(floor(cameraPosition)) >> 3);
    uint bank = uint(frameCounter) & 1u;
#ifdef WL_DENSE_GROUP_RANGE
    bool keepFineSupport = wlCounts[0] >= wlDenseGroupMinimumSources;
#else
    const bool keepFineSupport = false;
#endif
    for (int j = lane; j < 125; j += 8) {
        ivec3 neighbour = tile + ivec3(j % 5, (j / 5) % 5, j / 25) - 2;
        // Keep the whole near reflection domain and every visibility segment
        // leading to an in-view receiver, including lights behind the camera.
        vec3 relative = vec3(neighbour * 8 - ivec3(floor(cameraPosition))) + 4.0 - fract(cameraPosition);
        // A local visibility segment is at most fifteen blocks long. A tile
        // outside the raster view can still cast shadows on a visible surface.
        if (!wlMayShade(relative, vec3(4.0 + 16.0))) continue;
        uvec2 support = uvec2(0u);
        for (uint member = wlSourceTiles[sourceTile].y; member != 0u && any(notEqual(support, uvec2(~0u)));) {
            uvec4 lamp = wlSources[member - 1u];
            ivec3 block = wlPosition(lamp.x, neighbour * 8);
            block.y = wlSourceHeight[member - 1u];
            uvec3 bounds = uvec3(wlSourceBounds[member - 1u], wlSourceBoundsZ[member - 1u]);
            vec3 width;
            vec3 centre = vec3(block - neighbour * 8) + wlEmitterCentre(bounds, wlEmitterAnchor[member - 1u], width);
            support |= wlEmitterSupport(centre, float(lamp.y) + 0.005);
            member = lamp.w;
        }
        if (all(equal(support, uvec2(0u))))
            continue;
        uint key = wlKey(neighbour);
        uint hash = wlHash(key);
        uint slot = hash & (wlTileCount - 1u);
        for (uint n = 0u; n < wlProbeBudget(); ++n) {
            uint seen = atomicCompSwap(wlLitKeys[bank * wlTileCount + slot], 0u, key);
            if (seen == 0u || seen == key) {
                atomicOr(wlSupport[bank * wlTileCount + slot].x, support.x);
                atomicOr(wlSupport[bank * wlTileCount + slot].y, support.y);
                if (seen == 0u)
                    wlLitList[bank * wlTileCount + atomicAdd(wlCounts[2u + bank], 1u)] = slot;
                uint link = atomicAdd(wlCounts[8], 1u);
                if (link < wlGroupLinkCount) {
                    uint octants = wlGroupOctants(support, keepFineSupport);
                    uint group = sourceTile | (octants << 16u);
#ifdef WL_DENSE_GROUP_RANGE
                    // All valid nodes are republished in this phase after the
                    // original count reset, so neither stale nor crowded links are read.
                    if (keepFineSupport && (octants & 255u) != (octants >> 8u))
                        wlDenseGroupSupport[link] = support;
#endif
                    wlGroupLinks[link] = uvec2(atomicExchange(wlGroupHeads[slot], link + 1u), group);
                } else
                    atomicOr(wlGroupFlags[slot], wlGroupCrowded);
                break;
            }
            slot = (slot + wlProbeStride(hash)) & (wlTileCount - 1u);
            if (n + 1u == wlProbeBudget())
                atomicOr(wlCounts[7], 4u);
        }
    }
#endif
}
