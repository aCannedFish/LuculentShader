// A segment starts at a cell centre. The maximum level is fifteen and the
// projected sample offsets are at most 0.27, so five half-cell bits per
// direction enclose the whole bundle. Quantize outwards after the solve.
const uint wlReachValid = 0x80000000u;
vec3 wlReachNegative;
vec3 wlReachPositive;

uint wlPackReach() {
    uvec3 lo = uvec3(ceil(wlReachNegative * 2.0));
    uvec3 hi = uvec3(ceil(wlReachPositive * 2.0));
    uvec3 axes = lo | (hi << 5u);
    return wlReachValid | axes.x | (axes.y << 10u) | (axes.z << 20u);
}

// Check the same physical range in the old and new captures. A moving
// triangle entering or departing the volume changes its contribution.
// The complete compact-face and opaque geometry hash is checked separately.
uint wlPathSignature(ivec3 cell, uint reach) {
    uvec3 axes = uvec3(reach) >> uvec3(0, 10, 20);
    ivec3 lower = 2 * cell + 1 - ivec3(axes & 31u);
    ivec3 upper = 2 * cell + 1 + ivec3((axes >> 5u) & 31u);
    ivec3 first = lower >> 4;
    ivec3 last = upper >> 4;
    uint bank = 1u - (uint(frameCounter) & 1u);
    uint dependency = 0u;
    for (int z = first.z; z <= last.z; ++z) {
        for (int y = first.y; y <= last.y; ++y) {
            for (int x = first.x; x <= last.x; ++x) {
                ivec3 tile = ivec3(x, y, z);
                uint slot = wlFindLit(tile, bank);
                if (slot >= wlTileCount) continue;
                uvec3 data = wlShadowBounds[slot].xyz;
                if (data.x == 0u) continue;
                uvec3 mask = wlHalfCellMask(lower - tile * 16, upper - tile * 16);
                uvec3 occupied = uvec3(data.y & 65535u, data.z, data.y >> 16u);
                if (all(notEqual(mask & occupied, uvec3(0u))))
                    dependency += wlHash(data.x ^ wlKey(tile));
            }
        }
    }
    return dependency;
}
