// Build source lists and the sparse regions in which their light can reach a receiver.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_lights.glsl"
layout(local_size_x = 128) in;
#ifdef WL_EXPAND
const ivec3 workGroups = ivec3(512, 1, 1);
#else
const ivec3 workGroups = ivec3(2048, 1, 1);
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
    for (uint n = 0u; n < wlProbeLimit; ++n) {
        uint seen = atomicCompSwap(wlSourceTiles[slot].x, 0u, key);
        if (seen == 0u || seen == key) {
            uvec3 bounds = uvec3(wlSourceBounds[source], wlSourceBoundsZ[source]);
            atomicAdd(wlSourceHash[slot], wlHash(wlSources[source].x ^ wlHash(wlSources[source].z) ^
                                                 wlHash(wlSources[source].y) ^ wlHash(bounds.x) ^
                                                 wlHash(bounds.y + 1u) ^ wlHash(bounds.z + 2u)));
            wlSources[source].w = atomicExchange(wlSourceTiles[slot].y, source + 1u);
            if (seen == 0u)
                wlSourceTileList[atomicAdd(wlCounts[1], 1u)] = slot;
            return;
        }
        slot = (slot + wlProbeStride(hash)) & (wlTileCount - 1u);
    }
    atomicOr(wlCounts[7], 2u);
#else
    if (i >= wlCounts[1])
        return;
    uint sourceTile = wlSourceTileList[i];
    ivec3 tile = wlPosition(wlSourceTiles[sourceTile].x, ivec3(floor(cameraPosition)) >> 3);
    uint bank = uint(frameCounter) & 1u;
    for (int j = 0; j < 125; ++j) {
        ivec3 neighbour = tile + ivec3(j % 5, (j / 5) % 5, j / 25) - 2;
        // Keep the whole near reflection domain and every visibility segment
        // leading to an in-view receiver, including lights behind the camera.
        vec3 relative = vec3(neighbour * 8) + 4.0 - cameraPosition;
        if (max(abs(relative.x), max(abs(relative.y), abs(relative.z))) > 52.0) {
            vec3 view = (gbufferModelView * vec4(relative, 1.0)).xyz;
            float guard = 26.0;
            if (view.z > guard ||
                abs(view.x) * abs(gbufferProjection[0][0]) >
                    -view.z + guard * (1.0 + abs(gbufferProjection[0][0])) ||
                abs(view.y) * abs(gbufferProjection[1][1]) >
                    -view.z + guard * (1.0 + abs(gbufferProjection[1][1])))
                continue;
        }
        bool reaches = false;
        for (uint member = wlSourceTiles[sourceTile].y; member != 0u && !reaches;) {
            uvec4 lamp = wlSources[member - 1u];
            ivec3 block = wlPosition(lamp.x, neighbour * 8);
            block.y = wlSourceHeight[member - 1u];
            vec3 delta = abs(vec3(block - neighbour * 8) + 0.5 - 4.0) - 4.0;
            delta = max(delta, vec3(0.0));
            reaches = dot(delta, delta) <= pow(float(lamp.y) + 1.0, 2.0);
            member = lamp.w;
        }
        if (!reaches)
            continue;
        uint key = wlKey(neighbour);
        uint hash = wlHash(key);
        uint slot = hash & (wlTileCount - 1u);
        for (uint n = 0u; n < wlProbeLimit; ++n) {
            uint seen = atomicCompSwap(wlLitKeys[bank * wlTileCount + slot], 0u, key);
            if (seen == 0u || seen == key) {
                if (seen == 0u)
                    wlLitList[bank * wlTileCount + atomicAdd(wlCounts[2u + bank], 1u)] = slot;
                uint link = atomicAdd(wlCounts[8], 1u);
                if (link < wlGroupLinkCount) {
                    wlGroupLinks[link] = uvec2(atomicExchange(wlGroupHeads[slot], link + 1u), sourceTile);
                } else
                    atomicOr(wlGroupOverflow[slot], 1u);
                break;
            }
            slot = (slot + wlProbeStride(hash)) & (wlTileCount - 1u);
            if (n + 1u == wlProbeLimit)
                atomicOr(wlCounts[7], 4u);
        }
    }
#endif
}
