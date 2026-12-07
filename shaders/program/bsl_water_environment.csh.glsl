#define WATER_REFLECTION_COMPUTE
// Resolve air-side BSL misses on the anchors traced by composite9.
#include "/lib/atmosphere/clouds_water.glsl"
#include "/lib/core/space_forward.glsl"
#include "/lib/water/surface_access.glsl"
#include "/lib/water/reflected_environment.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);
layout(rgba16f) uniform image2D colorimg15;
uniform sampler2D colortex9;

void main() {
    if (isEyeInWater != 0 || WATER_REFLECTION_STRENGTH <= 0.0) return;
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pixel, imageSize(colorimg15)))) return;
    vec4 traced = imageLoad(colorimg15, pixel);
    if (traced.a < 1.0 || traced.a >= 2.0) return;
    vec4 surface = waterSurfaceAtPixel(colortex9, pixel);
    vec2 uv = (vec2(pixel) + 0.5) / vec2(viewWidth, viewHeight);
    vec3 origin = waterSurfacePosition(uv, surface.a);
    vec3 reflected = reflect(normalize(origin), decodeNormal(surface.xy));
    vec3 worldRay = normalize(mat3(gbufferModelViewInverse) * reflected);
    float skyExposure = max(surface.b * 1.25 - 0.25, 0.0);
    vec3 sky = waterEnvironment(viewToAbsoluteWorld(origin), worldRay, skyExposure, false);
    imageStore(colorimg15, pixel, vec4(traced.rgb + sky * (2.0 - traced.a), 1.0));
}
