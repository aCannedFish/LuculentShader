#define WL_RAW_RASTER_READ
#define RT_WATER_MATCH_LIGHTING
#define SIMPLE_VARYING in
/* RENDERTARGETS: 7 */
layout(location=0) out vec4 fullOut0;
#include "/lib/water/river_trace.glsl"
#include "/lib/water/dielectric_ray.glsl"
uniform sampler2D colortex7;
uniform sampler2D colortex15;

// Only rays emerging from the water bend the observed scene. Trace them from
// the actual raster face. Air-side colours and depths were saved before the
// viewmodel draw, so the local hand never appears in the Snell window.
void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    if (isEyeInWater != 1) {
        fullOut0 = texelFetch(colortex7, pixel, 0);
        return;
    }
    fullOut0 = vec4(0.0);
    vec4 surface = waterSurfaceAtPixel(colortex9, pixel);
    if (surface.a <= 0.0) return;
    vec2 uv = gl_FragCoord.xy / vec2(viewWidth, viewHeight);
    float opaque = texelFetch(depthtex2, pixel, 0).r;
    if (opaque < 0.999999 && -screenToView(uv, opaque).z + max(0.002, 0.0005 * surface.a) < surface.a) return;
    vec3 position = waterSurfacePosition(uv, surface.a);
    vec3 normal = riverNormal(surface.xy);
    WaterDielectricRay boundary = waterDielectricRay(normalize(position), normal, 1.333);
    if (boundary.discriminant <= 0.0) return;
    if (WATER_REFRACTION_STRENGTH <= 0.0) {
        vec3 colour = opaque < 0.999999 ? texelFetch(colortex15, pixel, 0).rgb
            : waterEnvironment(viewToAbsoluteWorld(position), mat3(gbufferModelViewInverse) * boundary.direction, surface.b, true);
        fullOut0 = vec4(colour, 1.0 - boundary.reflectance);
        return;
    }
    vec3 outgoing = riverTraceScene(colortex15, position, boundary.direction, surface.b, false, vec3(0.0));
    fullOut0 = vec4(outgoing, 1.0 - boundary.reflectance);
}
