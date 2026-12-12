#ifndef LUCULENT_WORLD_LIGHTS
#define LUCULENT_WORLD_LIGHTS
#include "/lib/rt/area_lights.glsl"
// Keys are on the world block lattice. Modular differences are exact throughout
// the supported Java render diameter (up to 32 chunks, vanilla height 384).
// The occupied bit is independent of the key, including at negative positions.
const uint wlSourceCount = 262144u;
const uint wlTileCount = 65536u;
const uint wlGroupCrowded = 1u;
const uint wlOutsideReceiverView = 2u;
const uint wlReceiverCount = 1048576u;
const uint wlGroupLinkCount = 1048576u;
const uint wlSpriteCount = 16384u;
const uint wlOpaqueSpriteBit = 0x80000000u;
// Each key uses an odd stride, giving it a full cycle over a power-of-two
// table. Bound failed lookups as well as inserts when a dense scene fills it.
// A uniform loop bound keeps nested shader paths from expanding 128 hash
// probes at every call site during native OpenGL program linking.
uniform int wlHashProbes;
uint wlProbeBudget() {
    return uint(clamp(wlHashProbes, 1, 128));
}
#if defined(WL_RAW_RASTER_READ) || defined(WL_RAW_SHADOW_WRITE)
// Read the writer's std430 storage in uint words. The raster stage
// exposes one unsized array to native program reflection.
#ifdef WL_RAW_SHADOW_WRITE
layout(std430, binding = 4) buffer WorldLightIndexRaster {
#else
layout(std430, binding = 4) readonly buffer WorldLightIndexRaster {
#endif
    uint wlIndexWords[];
};
uvec4 wlReadSources(uint index) {
    uint first = 16u + 4u * index;
    return uvec4(wlIndexWords[first], wlIndexWords[first + 1u], wlIndexWords[first + 2u], wlIndexWords[first + 3u]);
}
uvec2 wlReadSourceTiles(uint index) {
    uint first = 1310736u + 2u * index;
    return uvec2(wlIndexWords[first], wlIndexWords[first + 1u]);
}
uint wlReadLitKeys(uint index) {
    return wlIndexWords[1507344u + index];
}
uint wlReadReceiverKeys(uint index) {
    return wlIndexWords[3997712u + index];
}
int wlReadSourceHeight(uint index) {
    return int(wlIndexWords[6160400u + index]);
}
int wlReadReceiverHeight(uint index) {
    return int(wlIndexWords[6422544u + index]);
}
uint wlReadFaceMasks(uint index) {
    return wlIndexWords[7471120u + index];
}
uvec2 wlReadSourceBounds(uint index) {
    uint first = 10027024u + 2u * index;
    return uvec2(wlIndexWords[first], wlIndexWords[first + 1u]);
}
uint wlReadSourceBoundsZ(uint index) {
    return wlIndexWords[10551312u + index];
}
uint wlReadEmitterAnchor(uint index) {
    return wlIndexWords[11141136u + index];
}
uvec4 wlReadSpriteProof(uint index) {
    uint first = 10813456u + 4u * index;
    return uvec4(wlIndexWords[first], wlIndexWords[first + 1u], wlIndexWords[first + 2u], wlIndexWords[first + 3u]);
}
uvec2 wlReadSupport(uint index) {
    uint first = 10878992u + 2u * index;
    return uvec2(wlIndexWords[first], wlIndexWords[first + 1u]);
}
#else
layout(std430, binding = 4) buffer WorldLightIndex {
    // Counts: sources, source tiles, two lit-tile banks, exact triangles,
    // bin links, receivers, overflow flags, group links, glossy entries,
    // compact cells and irradiance cache hits.
    uint wlCounts[16];
    uvec4 wlSources[262144]; // block key, level, ranked RGB, link and optional face descriptor
    uint wlSourceList[262144];
    uvec2 wlSourceTiles[65536]; // tile key, first source
    uint wlSourceTileList[65536];
    uint wlLitKeys[131072]; // two frames of source influence tiles
    uint wlLitList[131072];
    uint wlGroupHeads[65536];
    uint wlGroupFlags[65536];
    uvec2 wlGroupLinks[1048576]; // next, source tile (bits 0..15) and supported octants (16..23)
    uint wlReceiverKeys[1048576];
    uint wlReceiverList[1048576];
    uint wlMissingGeometry[65536];
    int wlSourceHeight[262144];
    int wlReceiverHeight[1048576];
    uint wlFaceMasks[1048576];
    uint wlFaceList[1048576];
    uint wlGeometryHash[65536];
    uvec2 wlSourceHash[65536]; // shape/level, emitted colour
    uvec4 wlTileSignature[65536]; // blockers, emitter shapes, colours, direct blockers
    uvec2 wlSourceBounds[262144]; // packed extrema per axis below
    uint wlSourceBoundsZ[262144];
    uvec4 wlSpriteProof[16384]; // first texel, exclusive end, coverage/content signature, last request
    uvec2 wlSupport[131072]; // exact source-influence bounds in each two-block bin, two banks
    uint wlEmitterAnchor[262144]; // 17 bits of radiant rank, then 5 bits per coordinate
};
#define wlReadSources(index) wlSources[index]
#define wlReadSourceTiles(index) wlSourceTiles[index]
#define wlReadLitKeys(index) wlLitKeys[index]
#define wlReadReceiverKeys(index) wlReceiverKeys[index]
#define wlReadSourceHeight(index) wlSourceHeight[index]
#define wlReadReceiverHeight(index) wlReceiverHeight[index]
#define wlReadFaceMasks(index) wlFaceMasks[index]
#define wlReadSourceBounds(index) wlSourceBounds[index]
#define wlReadSourceBoundsZ(index) wlSourceBoundsZ[index]
#define wlReadEmitterAnchor(index) wlEmitterAnchor[index]
#define wlReadSpriteProof(index) wlSpriteProof[index]
#define wlReadSupport(index) wlSupport[index]
#endif


// Storage operands used by both typed compute and raw shadow writes.
#ifdef WL_RAW_SHADOW_WRITE
#define wlCountWord(i) wlIndexWords[0u + uint(i)]
#define wlSourceWord(i, c) wlIndexWords[16u + 4u * uint(i) + uint(c)]
#define wlBoundWord(i, c) wlIndexWords[10027024u + 2u * uint(i) + uint(c)]
#define wlEmitAnchorWord(i) wlIndexWords[11141136u + uint(i)]
#define wlBoundZWord(i) wlIndexWords[10551312u + uint(i)]
#define wlSourceSlotWord(i) wlIndexWords[1048592u + uint(i)]
#define wlReceiverKeyWord(i) wlIndexWords[3997712u + uint(i)]
#define wlReceiverSlotWord(i) wlIndexWords[5046288u + uint(i)]
#define wlSpriteWord(i, c) wlIndexWords[10813456u + 4u * uint(i) + uint(c)]
#define wlFaceMaskWord(i) wlIndexWords[7471120u + uint(i)]
#define wlFaceSlotWord(i) wlIndexWords[8519696u + uint(i)]
#define wlGeometryHashWord(i) wlIndexWords[9568272u + uint(i)]
#define wlSupportWord(i, c) wlIndexWords[10878992u + 2u * uint(i) + uint(c)]
#define wlMissingWord(i) wlIndexWords[6094864u + uint(i)]
#define wlStoreHeight(i, y) wlIndexWords[6422544u + uint(i)] = uint(y)
#define wlGetSpriteProof(i) uvec4(wlSpriteWord(i, 0), wlSpriteWord(i, 1), wlSpriteWord(i, 2), wlSpriteWord(i, 3))
#else
#define wlCountWord(i) wlCounts[(i)]
#define wlSourceWord(i, c) wlSources[(i)][(c)]
#define wlBoundWord(i, c) wlSourceBounds[(i)][(c)]
#define wlEmitAnchorWord(i) wlEmitterAnchor[(i)]
#define wlBoundZWord(i) wlSourceBoundsZ[(i)]
#define wlSourceSlotWord(i) wlSourceList[(i)]
#define wlReceiverKeyWord(i) wlReceiverKeys[(i)]
#define wlReceiverSlotWord(i) wlReceiverList[(i)]
#define wlSpriteWord(i, c) wlSpriteProof[(i)][(c)]
#define wlFaceMaskWord(i) wlFaceMasks[(i)]
#define wlFaceSlotWord(i) wlFaceList[(i)]
#define wlGeometryHashWord(i) wlGeometryHash[(i)]
#define wlSupportWord(i, c) wlSupport[(i)][(c)]
#define wlMissingWord(i) wlMissingGeometry[(i)]
#define wlStoreHeight(i, y) wlReceiverHeight[(i)] = (y)
#define wlGetSpriteProof(i) wlSpriteProof[(i)]
#endif

// Small models such as torches retain the most radiant observed point.
// Broad emitters keep the centre of their submitted model area.
bool wlHasCompactEmitter(uvec3 bounds) {
    ivec3 span = findMSB(bounds) - findLSB(bounds);
    bvec3 thin = lessThan(span, ivec3(12));
    return (thin.x && thin.y) || (thin.x && thin.z) || (thin.y && thin.z);
}

vec3 wlEmitterCentre(uvec3 bounds, uint anchor, out vec3 width) {
    vec3 lo = vec3(findLSB(bounds)) / 16.0;
    vec3 hi = vec3(findMSB(bounds)) / 16.0;
    width = hi - lo;
    vec3 centre = (lo + hi) * 0.5;
    if (wlHasCompactEmitter(bounds) && anchor != 0u) {
        vec3 observed = vec3(anchor & 31u, (anchor >> 5u) & 31u, (anchor >> 10u) & 31u) / 31.0;
        // On the narrow axes use the centre between opposite model faces,
        // so deterministic ranking ties cannot move the lamp sideways.
        observed = mix(observed, centre, lessThanEqual(width, vec3(0.19)));
        centre = clamp(observed, lo + width * 0.06, hi - width * 0.06);
        width = min(width, min(centre - lo, hi - centre) / 0.27);
    }
    return centre;
}

bool wlSupportsBin(uint tile, uint bank, ivec3 bin) {
    ivec3 p = bin & 3;
    int bit = p.x + 4 * p.y + 16 * (p.z & 1);
    return (wlReadSupport(bank * wlTileCount + tile)[p.z >> 1] & (1u << uint(bit))) != 0u;
}

// The inclusive bounds are local bin coordinates (0..3) inside one tile.
uvec2 wlBinBox(ivec3 first, ivec3 last) {
    uint x = ((2u << uint(last.x)) - 1u) & (15u << uint(first.x));
    uint y = ((1u << uint(4 * (last.y + 1))) - 1u) & (65535u << uint(4 * first.y));
    uint slab = (x * 0x1111u) & y;
    uvec2 mask = uvec2(0u);
    for (int z = first.z; z <= last.z; ++z)
        mask[z >> 1] |= slab << uint(16 * (z & 1));
    return mask;
}

// If capacity runs out, revoke only the previous-bank bins whose captured
// interfaces are incomplete. Rays outside those bins can still be certified.
#ifndef WL_RAW_RASTER_READ
void wlInvalidateBins(uint tile, uint bank, uvec2 missing) {
    uint slot = bank * wlTileCount + tile;
    if (missing.x != 0u) atomicAnd(wlSupportWord(slot, 0), ~missing.x);
    if (missing.y != 0u) atomicAnd(wlSupportWord(slot, 1), ~missing.y);
    atomicOr(wlMissingWord(tile), 1u);
}
#endif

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
    for (uint n = 0u; n < wlProbeBudget(); ++n) {
        uint seen = wlReadLitKeys(bank * wlTileCount + slot);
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
    for (uint n = 0u; n < wlProbeBudget(); ++n) {
        uint seen = wlReadSourceTiles(slot).x;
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
    for (uint n = 0u; n < wlProbeBudget(); ++n) {
        uint seen = wlReadReceiverKeys(slot);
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
    for (uint n = 0u; n < wlProbeBudget(); ++n) {
        uint seen = wlReadSources(slot).x;
        if (seen == key)
            return slot;
        if (seen == 0u)
            break;
        slot = (slot + wlProbeStride(hash)) & (wlSourceCount - 1u);
    }
    return wlSourceCount;
}
#endif
