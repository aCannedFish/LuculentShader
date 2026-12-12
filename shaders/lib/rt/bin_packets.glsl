// Ordinary one-based list heads end at 2^21. A larger value still fits
// the 22-bit head and points into the free end of the same link arena.
const uint wlPacketWidth = 32u;
const uint wlPacketWords = 64u; // 3 x 16 pairs of masks and 32 triangle IDs
const uint wlPacketIds = 48u;

// A bin is two blocks across. Keep the outermost band for positions on
// or beyond a boundary, including the tolerance of the original DDA.
uvec3 wlBinBands(vec3 relative) {
    return uvec3(clamp(floor(relative * 8.0), vec3(0.0), vec3(15.0)));
}
