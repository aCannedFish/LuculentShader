#ifndef LUCULENT_NATIVE_LIGHT_CELLS
#define LUCULENT_NATIVE_LIGHT_CELLS
#include "/lib/uniforms.glsl"
#include "/lib/rt/lights.glsl"

// Native near-field occupancy shared by shadow capture, water and probe queries.
// Capturing a block does not require the receiver irradiance or visibility cache.
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
const uint LPV_GLASS = 1u;
const uint LPV_SOLID = 2u;
const uint LPV_EMITTER = 3u;
// Existing kind zero plus a dedicated bit keeps native lava in the capture
// volume without making it a world-light emitter or a water occupancy vote.
const uint RT_NATIVE_LAVA_BIT = 1u << 29u;

ivec3 lpvShape() {
    return ivec3(COLOURED_VOLUME_SIZE, COLOURED_VOLUME_SIZE / 2, COLOURED_VOLUME_SIZE);
}

ivec3 lpvOrigin(vec3 camera) {
    return ivec3(floor(camera)) - lpvShape() / 2;
}

bool lpvInside(ivec3 cell) {
    return all(greaterThanEqual(cell, ivec3(0))) && all(lessThan(cell, lpvShape()));
}

int lpvIndex(ivec3 cell) {
    ivec3 shape = lpvShape();
    return cell.x + shape.x * (cell.y + shape.y * cell.z);
}

ivec3 lpvCell(int index) {
    ivec3 shape = lpvShape();
    return ivec3(index % shape.x, (index / shape.x) % shape.y, index / (shape.x * shape.y));
}

int rtNativeLavaLevel(ivec3 cell) {
    if (!lpvInside(cell)) return 0;
    uint material = rtNativeCells[lpvIndex(cell)];
    return (material & RT_NATIVE_LAVA_BIT) != 0u ? int((material >> 24u) & 15u) : 0;
}

uint lpvVoxel(ivec3 cell) {
    if (!lpvInside(cell)) return 0u;
    int index = lpvIndex(cell);
    uint material = rtNativeCells[index];
    if ((material >> 30u) == LPV_EMITTER)
        material = (material & 0xff000000u) | (rtEmissionTints[index] & 0xffffffu);
    return material;
}

// 后半段保存原生顶点的几何投票：0未知、1只有完整方块角点、2出现内部顶点。
// 仅辅助隐藏反射面的置信度，不以整格几何替代原生反射表面。
bool lpvFullCubeGeometry(ivec3 cell) {
    if (!lpvInside(cell)) return false;
    ivec3 shape = lpvShape();
    int index = lpvIndex(cell) + shape.x * shape.y * shape.z;
    int width = imageSize(colorimg5).x;
    return imageLoad(colorimg5, ivec2(index % width, index / width)).r == 1u;
}

uint lpvKind(uint material) {
    return material >> 30u;
}

vec3 lpvColour(uint material) {
    return vec3(material & 255u, (material >> 8u) & 255u,
        (material >> 16u) & 255u) / 255.0;
}

float lpvEmission(uint material) {
    return float((material >> 24u) & 15u);
}

bool lpvOpaque(uint material) {
    return lpvKind(material) == LPV_SOLID
        || (lpvKind(material) == LPV_EMITTER && (material & (1u << 28u)) != 0u);
}
#endif
#endif
