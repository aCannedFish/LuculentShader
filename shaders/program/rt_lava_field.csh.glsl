// Compute the native-style blocklight range in fourteen one-block passes.
// Use actual source levels and opaque cells, independent of the coloured light cache.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/native_cells.glsl"
#include "/lib/rt/lava_light_storage.glsl"

layout(local_size_x = 8, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(8, 8, 16);

#if SIMPLE_DIMENSION != 1 && ENABLE_COLOURED_LIGHTING == 1
#ifdef RT_LAVA_FIELD_SEED
shared uint hasSource;

void main() {
    if (gl_LocalInvocationIndex == 0u) hasSource = 0u;
    barrier();

    ivec3 cell = ivec3(gl_GlobalInvocationID);
    uint material = lpvVoxel(cell);
    uint level = 0u;
    int nativeLevel = rtNativeLavaLevel(cell);
    if (nativeLevel != 0) {
        vec3 cameraRelative = vec3(cell - lpvShape() / 2) + 0.5 - fract(cameraPosition);
        level = uint(round(float(nativeLevel * int(rtLavaLevelScale)) * rtLavaBoundaryWeight(cameraRelative)));
    }
    rtLavaLevels[lpvIndex(cell)] = level == 0u && lpvOpaque(material) ? rtLavaOpaque : level;
    if (level != 0u) atomicOr(hasSource, 1u);

    barrier();
    if (gl_LocalInvocationIndex == 0u && hasSource != 0u) {
        atomicMax(rtLavaFieldStamp, uint(frameCounter) + 1u);
    }
}
#else
const int readBank = (RT_LAVA_FIELD_STEP & 1) * rtLavaCellCount;
const int writeBank = rtLavaCellCount - readBank;

// A missing neighbor or an opaque voxel supplies no outgoing light.
uint neighborLevel(ivec3 cell) {
    if (!lpvInside(cell)) return 0u;
    uint value = rtLavaLevels[readBank + lpvIndex(cell)];
    return value == rtLavaOpaque ? 0u : value;
}

void main() {
    if (rtLavaFieldStamp != uint(frameCounter) + 1u) return;
    ivec3 cell = ivec3(gl_GlobalInvocationID);
    int index = lpvIndex(cell);
    uint centre = rtLavaLevels[readBank + index];
    if (centre == rtLavaOpaque) {
        rtLavaLevels[writeBank + index] = rtLavaOpaque;
        return;
    }

    uint horizontal = max(neighborLevel(cell - ivec3(1, 0, 0)), neighborLevel(cell + ivec3(1, 0, 0)));
    uint vertical = max(neighborLevel(cell - ivec3(0, 1, 0)), neighborLevel(cell + ivec3(0, 1, 0)));
    uint depth = max(neighborLevel(cell - ivec3(0, 0, 1)), neighborLevel(cell + ivec3(0, 0, 1)));
    uint adjacent = max(rtLavaLevelScale, max(horizontal, max(vertical, depth)));
    rtLavaLevels[writeBank + index] = max(centre, adjacent - rtLavaLevelScale);
}
#endif
#else
void main() {}
#endif
