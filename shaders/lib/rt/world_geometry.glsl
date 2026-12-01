#ifndef LUCULENT_WORLD_GEOMETRY
#define LUCULENT_WORLD_GEOMETRY
#include "/lib/rt/scene.glsl"
#include "/lib/rt/world_lights.glsl"
const uint wlTriangleLimit = 524288u;
const uint wlBinLinkLimit = 2097152u;
layout(std430, binding = 5) buffer WorldLightGeometry {
    uint wlBinHeads[4194304]; // 64 two-block bins per light-influence tile
    uvec2 wlBinLinks[2097152];
    RtTriangle wlTriangles[];
};
uint wlBinAddress(uint tile, ivec3 cell) {
    ivec3 p = cell & 3;
    return 64u * tile + uint(p.x + 4 * (p.y + 4 * p.z));
}
#endif
