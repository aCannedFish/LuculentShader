// Reuse visibility only while the contributing emitters and their possible
// shadow paths still see the same submitted world geometry.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_lights.glsl"
#include "/lib/rt/receiver_view.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1024, 1, 1);

// Receiver centres are inside the receiving tile. Every area-light endpoint
// is inside its source block. Their segments fit inside the box of both tiles.
void wlIncludeGroup(uint source, ivec3 receiver, inout ivec3 first, inout ivec3 last, inout uvec2 signature) {
    uint key = wlSourceTiles[source].x;
    ivec3 tile = wlPosition(key, receiver);
    first = min(first, tile);
    last = max(last, tile);
    signature += uvec2(wlHash(key ^ wlSourceHash[source].x), wlHash(key ^ wlSourceHash[source].y));
}

void main() {
    uint bank = uint(frameCounter) & 1u;
    uint i = gl_GlobalInvocationID.x;
    if (i >= wlCounts[2u + bank]) return;
    uint slot = wlLitList[bank * wlTileCount + i];
    ivec3 tile = wlPosition(wlLitKeys[bank * wlTileCount + slot], ivec3(floor(cameraPosition)) >> 3);
    vec3 relative = vec3(tile * 8 - ivec3(floor(cameraPosition))) + 4.0 - fract(cameraPosition);
    if (!wlMayShade(relative, vec3(4.0))) {
        wlGroupFlags[slot] |= wlOutsideReceiverView;
        wlTileSignature[slot] = uvec4(0u);
        return;
    }

    ivec3 first = tile;
    ivec3 last = tile;
    uvec2 sources = uvec2(0u);
    if ((wlGroupFlags[slot] & wlGroupCrowded) == 0u) {
        for (uint node = wlGroupHeads[slot]; node != 0u;) {
            uvec2 link = wlGroupLinks[node - 1u];
            wlIncludeGroup(link.y & (wlTileCount - 1u), tile, first, last, sources);
            node = link.x;
        }
    } else {
        // Match the shade pass's exhaustive fallback if the link arena fills.
        for (int j = 0; j < 125; ++j) {
            ivec3 neighbour = tile + ivec3(j % 5, (j / 5) % 5, j / 25) - 2;
            uint source = wlFindSourceTile(neighbour);
            if (source < wlTileCount) wlIncludeGroup(source, tile, first, last, sources);
        }
    }

    uint geometry = 0u;
    for (int z = first.z; z <= last.z; ++z) {
        for (int y = first.y; y <= last.y; ++y) {
            for (int x = first.x; x <= last.x; ++x) {
                ivec3 neighbour = ivec3(x, y, z);
                uint geo = wlFindLit(neighbour, 1u - bank);
                if (geo < wlTileCount) {
                    uvec2 covered = wlSupport[(1u - bank) * wlTileCount + geo];
                    geometry += wlHash(wlGeometryHash[geo] ^ wlKey(neighbour)
                        ^ wlHash(covered.x) ^ wlHash(covered.y + 1u)
                        ^ (wlMissingGeometry[geo] * 0x51ba3457u));
                }
            }
        }
    }
    wlTileSignature[slot] = uvec4(geometry, sources, 0u);
}
