#ifndef LUCULENT_WINDOW_MEDIUM_GRID
#define LUCULENT_WINDOW_MEDIUM_GRID
// The plant columns are idle when the eye is under water. Reuse only that
// arena, cleared and stamped at frame start, for near-field interface facts.
const ivec3 wmShape = ivec3(64, 32, 64);
const int wmCellCount = 131072;
const int wmColumns = 4096;
const int wmWaterGroupCount = 16;
const uint wmWaterFractionMask = 1023u;
const uint wmWaterFlatBit = 1024u;
const uint wmWaterFlatVoteShift = 28u;
ivec3 wmCell(vec3 local) {
    return ivec3(floor(local)) + wmShape / 2;
}
bool wmInside(ivec3 cell) {
    return all(greaterThanEqual(cell, ivec3(0))) && all(lessThan(cell, wmShape));
}
int wmColumn(ivec3 c) { return c.x + 64 * c.z; }
int wmWaterTop(int column) { return wmCellCount + wmColumns + column; }
int wmWaterOwnerHeight(uint record) { return int(record >> 11u) - 1; }
int wmDryMask(ivec3 c) { return wmCellCount + 2 * wmColumns + wmColumn(c); }
int wmWaterGroup(ivec2 group) { return wmCellCount + 3 * wmColumns + group.x + 4 * group.y; }
// One spare field stores the minimum fractional top within the same highest
// owner layer. The previous cell and group addresses stay unchanged.
int wmWaterTopMinimum(int column) { return wmCellCount + 3 * wmColumns + wmWaterGroupCount + column; }
int wmSlot(ivec3 c) { return wmColumn(c) + wmColumns * c.y; }
bool wmFullFace(uint votes) {
    return (votes & 9u) == 9u || (votes & 6u) == 6u;
}
#endif
