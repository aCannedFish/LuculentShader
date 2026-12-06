// Compute the same optical-depth integral used for the air volume once per
// world-aligned cell. Opaque, forward and composite passes share these texels.
#define LUCULENT_WRITE_SURFACE_CLOUD_FIELD
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/atmosphere/sky_noise.glsl"
#include "/lib/lighting/air_shadow_deferred_ambient.glsl"
#include "/lib/lighting/surface_cloud_field.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(0.125, 0.125);

void main() {
#if SIMPLE_DIMENSION == 0
    if (isEyeInWater != 0 || CLOUD_SHADOW_STRENGTH <= 0.0 || CLOUD_OPACITY <= 0.0) return;
    ivec2 cell = ivec2(gl_GlobalInvocationID.xy);
    ivec2 size = max(ivec2(floor(vec2(viewWidth, viewHeight) * 0.125)), ivec2(1));
    if (any(greaterThanEqual(cell, size))) return;
    vec3 sun = safeNormalize(mat3(gbufferModelViewInverse) * sunPosition, vec3(0.0, 1.0, 0.0));
    float shadow = buildAirCloudShadow((vec2(cell) + 0.5) / vec2(size), sun);
    storeSurfaceCloudField(cell, shadow);
#endif
}
