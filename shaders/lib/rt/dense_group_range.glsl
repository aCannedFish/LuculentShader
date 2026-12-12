// Preserve the existing source group's conservative receiver-bin support.
// The native group node still owns its ordering, tile key and octant bits.
layout(std430, binding = 3) restrict buffer WlDenseGroupRange {
    // X is the sum of non-opaque or actor triangle hashes. Y and Z hold
    // their half-cell occupancy on XZ and Y, W the source cells on XYZ.
    uvec4 wlShadowBounds[65536];
    // Compare the previous draw's source key and RGB, even when the
    // concurrent hash table assigns a lamp a different slot this frame.
    uvec2 wlPreviousSource[262144];
    uvec2 wlChangedLevels[65536]; // source tile, then incident receiver tile
    uint wlReceiverReach[1048576]; // six half-cell distances and the cache mode
    uvec4 wlPriorShadow[65536]; // previous dynamic hash, occupancy and original tile key
    uvec2 wlDenseGroupSupport[];
};

const uint wlDenseGroupMinimumSources = 2048u;
const uint wlCheckDynamicPaths = 4u;

// Every lamp of the same strength shares a bit. A match conservatively
// recomputes all visible contributions with their current individual RGB.
uint wlLevelBit(uint level) {
    return 1u << min(level, 31u);
}

// Each axis has sixteen half cells. Keep the inclusive interval even
// for an interface that touches the tile only at its outer boundary.
uvec3 wlHalfCellMask(ivec3 first, ivec3 last) {
    uvec3 lo = uvec3(clamp(first, ivec3(0), ivec3(15)));
    uvec3 hi = uvec3(clamp(last, ivec3(0), ivec3(15)));
    return ((uvec3(2u) << hi) - 1u) & (uvec3(0xffffu) << lo);
}
