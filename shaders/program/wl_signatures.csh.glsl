// Reuse visibility only while the contributing emitters and their possible
// shadow paths still see the same submitted world geometry.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_lights.glsl"
#include "/lib/rt/receiver_view.glsl"
bool wlHasArea;
#if SIMPLE_DIMENSION == -1 && ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0
#define WL_DENSE_GROUP_RANGE
#include "/lib/rt/dense_group_range.glsl"
// One invocation owns a receiver tile. Bounds stay on the integer lattice
// to preserve half-cell precision at large positive and negative coordinates.
ivec3 wlRayFirst;
ivec3 wlRayLast;
uint wlIncidentChanges;

// Dense receivers add their own dynamic dependencies after the static
// signature is known. A separating axis still rejects the entire tile.
uint wlDirectGeometry(uint slot, ivec3 tile, inout bool checkPaths) {
    uint full = wlGeometryHash[slot];
    uvec3 dynamicData = wlShadowBounds[slot].xyz;
    if (dynamicData.x == 0u) return full;
    uvec3 mask = wlHalfCellMask(wlRayFirst - tile * 16, wlRayLast - tile * 16);
    uvec3 occupied = uvec3(dynamicData.y & 0xffffu, dynamicData.z, dynamicData.y >> 16u);
    bool outside = any(equal(mask & occupied, uvec3(0u)));
    if (!outside && wlCounts[0] >= wlDenseGroupMinimumSources) {
        checkPaths = true;
        return full - dynamicData.x;
    }
    return outside ? full - dynamicData.x : full;
}
#endif
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1024, 1, 1);

// Receiver centres are inside the receiving tile. Every area-light endpoint
// is inside its source block. Their segments fit inside the box of both tiles.
void wlIncludeGroup(uint source, ivec3 receiver, inout ivec3 first, inout ivec3 last, inout uvec2 signature) {
    uint key = wlSourceTiles[source].x;
    ivec3 tile = wlPosition(key, receiver);
    first = min(first, tile);
    last = max(last, tile);
    wlHasArea = wlHasArea || (wlSourceTiles[source].y & wlAreaTileBit) != 0u;
#ifdef WL_DENSE_GROUP_RANGE
    uint lanes = wlShadowBounds[source].w;
    wlIncidentChanges |= wlChangedLevels[source].x;
    uvec3 occupied = (uvec3(lanes) >> uvec3(0, 8, 16)) & 255u;
    wlRayFirst = min(wlRayFirst, tile * 16 + 2 * findLSB(occupied));
    wlRayLast = max(wlRayLast, tile * 16 + 2 * (findMSB(occupied) + 1));
#endif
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
    wlHasArea = false;
#ifdef WL_DENSE_GROUP_RANGE
    wlRayFirst = tile * 16 + 1;
    wlRayLast = tile * 16 + 15;
    wlIncidentChanges = 0u;
    uint direct = 0u;
    bool checkPaths = false;
#endif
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
                    uint region = wlKey(neighbour) ^ wlHash(covered.x) ^ wlHash(covered.y + 1u)
                                ^ (wlMissingGeometry[geo] * 0x51ba3457u);
                    geometry += wlHash(wlGeometryHash[geo] ^ region);
#ifdef WL_DENSE_GROUP_RANGE
                    direct += wlHash(wlDirectGeometry(geo, neighbour, checkPaths) ^ region);
#endif
                }
            }
        }
    }
    if (wlHasArea) wlGroupFlags[slot] |= wlAreaGroupBit;
#ifdef WL_DENSE_GROUP_RANGE
    wlTileSignature[slot] = uvec4(geometry, sources, direct);
    if (checkPaths) wlGroupFlags[slot] |= wlCheckDynamicPaths;
    wlChangedLevels[slot].y = wlIncidentChanges;
#else
    wlTileSignature[slot] = uvec4(geometry, sources, 0u);
#endif
}
