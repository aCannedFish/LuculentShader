#include "/lib/lighting/local_volume.glsl"
#include "/lib/water_plant_surface.glsl"
#include "/lib/water/window_medium_grid.glsl"
layout(local_size_x=256) in;
// Two plant columns per invocation. The largest lighting volume needs a longer dispatch.
#if (ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0) && COLOURED_VOLUME_SIZE == 96
const ivec3 workGroups = ivec3(1728, 1, 1);
#else
const ivec3 workGroups = ivec3(512, 1, 1);
#endif
void main() {
#if SIMPLE_DIMENSION == 0
    int face = int(gl_GlobalInvocationID.x);
    if (face == 0) {
        imageStore(colorimg5, ivec2(31, imageSize(colorimg5).y - 1), uvec4(0u));
    }
    if (isEyeInWater != 1 && face < waterPlantCells / 2) {
        imageStore(colorimg5, waterPlantAddress(face), uvec4(0u));
        imageStore(colorimg5, waterPlantAddress(face + waterPlantCells / 2), uvec4(0u));
    }
    if (isEyeInWater == 1 && face < wmCellCount) {
        imageStore(colorimg5, waterPlantAddress(face), uvec4(0u));
        if (face < 4 * wmColumns + wmWaterGroupCount)
            imageStore(colorimg5, waterPlantAddress(wmCellCount + face), uvec4(0u));
    }
    if (face == 0) imageStore(colorimg5, ivec2(25, imageSize(colorimg5).y - 1), uvec4(uint(frameCounter) + 1u));
#endif
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
    int index = int(gl_GlobalInvocationID.x);
    ivec2 size = imageSize(colorimg5);
    ivec2 pixel = ivec2(index % size.x, index / size.x);
    ivec3 shape = lpvShape();
    int cells = shape.x * shape.y * shape.z;
    if (all(lessThan(pixel, size)) && index < cells) {
        imageStore(colorimg5, pixel, uvec4(0u));
        imageStore(colorimg5, pixel + ivec2(0, cells / size.x), uvec4(0u));
    }
#endif
}
