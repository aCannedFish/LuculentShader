#ifndef LUCULENT_RT_DIRTY
#define LUCULENT_RT_DIRTY
// Ring slots follow fixed four-block world tiles. Commutative accumulation
// makes geometry-change detection independent of native triangle draw order.
uint rtMixBits(uint value) {
    value ^= value >> 16u;
    value *= 0x7feb352du;
    value ^= value >> 15u;
    value *= 0x846ca68bu;
    return value ^ (value >> 16u);
}

uint rtPositionHash(ivec3 position) {
    uvec3 p = uvec3(position);
    return rtMixBits(p.x ^ rtMixBits(p.y) ^ rtMixBits(p.z + 9u));
}

int rtRingTile(ivec3 key) {
    return rtTileIndex(key & (rtTileCount - 1));
}
#endif
