#ifndef LUCULENT_CLOUD_SHADOW_GRID
#define LUCULENT_CLOUD_SHADOW_GRID
// Fixed world cells align the surface and air shadow lookups as the camera moves.
const float AIR_SHADOW_EXTENT = 256.0;

vec2 airShadowOrigin() {
    vec2 size = max(floor(vec2(viewWidth, viewHeight) * 0.125), vec2(1.0));
    vec2 cell = vec2(2.0 * AIR_SHADOW_EXTENT) / size;
    return floor(cameraPosition.xz / cell) * cell;
}
#endif
