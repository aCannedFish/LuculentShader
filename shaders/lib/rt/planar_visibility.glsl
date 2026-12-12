// One bit per fully visible level-15 unit top face in an 8x8 source tile.
// Bit 29 is outside the 24-bit next link, inline tail and source-slot hint.
const uint wlPlanarFlag = 0x20000000u;
// A tagged link can be tested before reading the target record.
const uint wlPlaneLink = 0x40000000u;

// The native tile list spans at most two neighbouring tiles in each axis.
// All represented emitters share the exact height and 24-bit radiant colour.
uvec2 wlPlanarHeader(ivec3 emitter, ivec3 receiver, uint rgb) {
    ivec2 tileOffset = (emitter.xz >> 3) - (receiver.xz >> 3) + 2;
    uint height = uint(emitter.y - receiver.y + 16);
    return uvec2(wlPlanarFlag | (height << 24u),
                 (rgb & 0xffffffu) | (uint(tileOffset.x) << 24u) | (uint(tileOffset.y) << 27u));
}

// Reconstruct the physical tile origin before adding an individual member.
ivec3 wlPlanarOrigin(uvec2 node, ivec3 receiver) {
    ivec2 tileOffset = ivec2((node.y >> 24u) & 7u, (node.y >> 27u) & 7u) - 2;
    ivec2 base = ((receiver.xz >> 3) + tileOffset) * 8;
    return ivec3(base.x, receiver.y + int((node.x >> 24u) & 31u) - 16, base.y);
}

// Remove one exact visible position in deterministic row order.
ivec3 wlTakePlanarOffset(inout uvec2 mask) {
    int halfIndex = int(mask.x == 0u);
    uint activeBits = mask[halfIndex];
    int position = findLSB(activeBits) + 32 * halfIndex;
    mask[halfIndex] = activeBits & (activeBits - 1u);
    return ivec3(position & 7, 0, position >> 3);
}
