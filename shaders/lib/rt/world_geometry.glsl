#ifndef LUCULENT_WORLD_GEOMETRY
#define LUCULENT_WORLD_GEOMETRY
#include "/lib/rt/scene.glsl"
#include "/lib/rt/world_lights.glsl"
const uint wlTriangleLimit = 1048576u;
const uint wlBinLinkLimit = 2097152u;
// Node zero is empty and 2^21 is the largest valid one-based index.
// The upper bits identify which lattice planes have a compact face in the bin.
const uint wlBinNodeMask = (1u << 22u) - 1u;
uint wlBinPlane(int axis, int offset) {
    return 1u << uint(22 + 3 * axis + offset);
}
#ifdef WL_RAW_SHADOW_WRITE
layout(std430, binding = 5) buffer WorldShadowGeometry {
    layout(offset = 33554432) RtTriangle wlTriangles[];
};
#else
layout(std430, binding = 5) buffer WorldLightGeometry {
    uint wlBinHeads[4194304]; // 64 two-block bins per light-influence tile
    uvec2 wlBinLinks[2097152];
    RtTriangle wlTriangles[];
};
#endif
uint wlBinAddress(uint tile, ivec3 cell) {
    ivec3 p = cell & 3;
    return 64u * tile + uint(p.x + 4 * (p.y + 4 * p.z));
}
#endif
