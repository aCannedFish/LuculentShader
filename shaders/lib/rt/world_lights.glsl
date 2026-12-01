#ifndef LUCULENT_WORLD_LIGHTS
#define LUCULENT_WORLD_LIGHTS
// Keys are on the world block lattice. Modular differences are exact throughout
// the supported Java render diameter (up to 32 chunks, vanilla height 384).
// The occupied bit is independent of the key, including at negative positions.
const uint wlSourceCount = 262144u;
const uint wlTileCount = 65536u;
const uint wlReceiverCount = 524288u;
const uint wlGroupLinkCount = 1048576u;
const uint wlSpriteCount = 16384u;
const uint wlOpaqueSpriteBit = 0x80000000u;
// Each key uses an odd stride, giving it a full cycle over a power-of-two
// table. Bound failed lookups as well as inserts when a dense scene fills it.
const uint wlProbeLimit = 128u;
layout(std430, binding = 4) buffer WorldLightIndex {
    // Counts: sources, source tiles, two lit-tile banks, exact triangles,
    // bin links, receivers, overflow flags, group links, glossy entries,
    // compact cells and irradiance cache hits.
    uint wlCounts[16];
    uvec4 wlSources[262144]; // block key, emitted level, ranked RGB, next
    uint wlSourceList[262144];
    uvec2 wlSourceTiles[65536]; // tile key, first source
    uint wlSourceTileList[65536];
    uint wlLitKeys[131072]; // two frames of source influence tiles
    uint wlLitList[131072];
    uint wlGroupHeads[65536];
    uint wlGroupOverflow[65536];
    uvec2 wlGroupLinks[1048576];
    uint wlReceiverKeys[524288];
    uint wlReceiverList[524288];
    uint wlMissingGeometry[65536];
    int wlSourceHeight[262144];
    int wlReceiverHeight[524288];
    uint wlFaceMasks[524288];
    uint wlFaceList[524288];
    uint wlGeometryHash[65536];
    uint wlSourceHash[65536];
    uvec2 wlTileSignature[65536];
    uvec2 wlSourceBounds[262144]; // packed extrema per axis below
    uint wlSourceBoundsZ[262144];
    uvec4 wlSpriteProof[16384]; // first texel, exclusive end, coverage/content signature, last request
};

uint wlHash(uint k) {
    k ^= k >> 16u;
    k *= 0x7feb352du;
    k ^= k >> 15u;
    k *= 0x846ca68bu;
    return k ^ (k >> 16u);
}
uint wlProbeStride(uint hash) {
    return (hash >> 16u) | 1u;
}
uint wlKey(ivec3 block) {
    uvec3 p = uvec3(block) & uvec3(2047, 511, 2047);
    return 0x80000000u | p.x | (p.z << 11u) | (p.y << 22u);
}
ivec3 wlPosition(uint key, ivec3 reference) {
    ivec3 p = ivec3(int(key & 2047u), int((key >> 22u) & 511u), int((key >> 11u) & 2047u));
    ivec3 halfPeriod = ivec3(1024, 256, 1024);
    return reference + ((p - reference + halfPeriod) & (2 * halfPeriod - 1)) - halfPeriod;
}
// Lookups and insertions follow the same probe sequence. Empty slots and a
// depleted probe budget both denote an unavailable entry.
uint wlFindLit(ivec3 tile, uint bank) {
    uint key = wlKey(tile);
    uint hash = wlHash(key);
    uint slot = hash & (wlTileCount - 1u);
    for (uint n = 0u; n < wlProbeLimit; ++n) {
        uint seen = wlLitKeys[bank * wlTileCount + slot];
        if (seen == key)
            return slot;
        if (seen == 0u)
            break;
        slot = (slot + wlProbeStride(hash)) & (wlTileCount - 1u);
    }
    return wlTileCount;
}
uint wlFindSourceTile(ivec3 tile) {
    uint key = wlKey(tile);
    uint hash = wlHash(key);
    uint slot = hash & (wlTileCount - 1u);
    for (uint n = 0u; n < wlProbeLimit; ++n) {
        uint seen = wlSourceTiles[slot].x;
        if (seen == key)
            return slot;
        if (seen == 0u)
            break;
        slot = (slot + wlProbeStride(hash)) & (wlTileCount - 1u);
    }
    return wlTileCount;
}
uint wlFindReceiver(ivec3 cell) {
    uint key = wlKey(cell);
    uint hash = wlHash(key);
    uint slot = hash & (wlReceiverCount - 1u);
    for (uint n = 0u; n < wlProbeLimit; ++n) {
        uint seen = wlReceiverKeys[slot];
        if (seen == key)
            return slot;
        if (seen == 0u)
            break;
        slot = (slot + wlProbeStride(hash)) & (wlReceiverCount - 1u);
    }
    return wlReceiverCount;
}
uint wlFindSource(uint key) {
    uint hash = wlHash(key);
    uint slot = hash & (wlSourceCount - 1u);
    for (uint n = 0u; n < wlProbeLimit; ++n) {
        uint seen = wlSources[slot].x;
        if (seen == key)
            return slot;
        if (seen == 0u)
            break;
        slot = (slot + wlProbeStride(hash)) & (wlSourceCount - 1u);
    }
    return wlSourceCount;
}
#endif
