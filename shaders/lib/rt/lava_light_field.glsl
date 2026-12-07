#ifndef LUCULENT_LAVA_LIGHT_FIELD
#define LUCULENT_LAVA_LIGHT_FIELD

#include "/lib/rt/native_cells.glsl"
#include "/lib/rt/lava_light_storage.glsl"

// Sample the four air-side cells on the actual surface's tangent plane.
// A diagonal may interpolate only if it connects through an open side.
float rtLavaLightLevel(vec3 world, vec3 geometricNormal) {
#if SIMPLE_DIMENSION != 1 && ENABLE_COLOURED_LIGHTING == 1
    if (rtLavaFieldStamp != uint(frameCounter) + 1u) return 0.0;
    vec3 point = world - vec3(lpvOrigin(cameraPosition)) + geometricNormal * 0.035;
    ivec3 homeCell = ivec3(floor(point));
    if (!lpvInside(homeCell)) return 0.0;

    vec3 magnitude = abs(geometricNormal);
    int axis = magnitude.x >= max(magnitude.y, magnitude.z) ? 0 : (magnitude.y >= magnitude.z ? 1 : 2);
    int a = (axis + 1) % 3;
    int b = (axis + 2) % 3;
    vec3 grid = point - 0.5;
    ivec3 first = ivec3(floor(grid));
    first[axis] = homeCell[axis];
    int home = homeCell[a] - first[a] + 2 * (homeCell[b] - first[b]);
    vec2 fraction = fract(vec2(grid[a], grid[b]));
    vec4 weights = vec4(1.0 - fraction.x, fraction.x, 1.0 - fraction.x, fraction.x)
        * vec4(1.0 - fraction.y, 1.0 - fraction.y, fraction.y, fraction.y);

    uvec4 levels;
    for (int i = 0; i < 4; ++i) {
        ivec3 cell = first;
        cell[a] += i & 1;
        cell[b] += i >> 1;
        levels[i] = lpvInside(cell) ? rtLavaLevels[rtLavaFinalBank + lpvIndex(cell)] : rtLavaOpaque;
    }
    if (levels[home] == rtLavaOpaque) return 0.0;
    if (levels[home ^ 1] == rtLavaOpaque && levels[home ^ 2] == rtLavaOpaque) {
        levels[home ^ 3] = rtLavaOpaque;
    }
    vec4 open = vec4(lessThan(levels, uvec4(rtLavaOpaque)));
    vec4 supported = weights * open;
    float level = dot(vec4(levels), supported) / max(dot(supported, vec4(1.0)), 0.0001);
    vec3 cameraRelative = point - vec3(lpvShape() / 2) - fract(cameraPosition);
    return level * rtLavaBoundaryWeight(cameraRelative) / float(rtLavaLevelScale);
#else
    return 0.0;
#endif
}

#endif
