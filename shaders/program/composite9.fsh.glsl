#define WL_RAW_RASTER_READ
#define RT_WATER_MATCH_LIGHTING
#define SIMPLE_VARYING in
/* RENDERTARGETS: 15 */
layout(location=0) out vec4 fullOut0;
#include "/lib/water/river_trace.glsl"
in vec3 vRiverScatter;

// The native liquid face supplies the slope for both air-side reflection and
// the underside of the surface. A reflection remains in its incident medium.
void main() {
    fullOut0 = vec4(0.0);
    if (isEyeInWater > 1 || (isEyeInWater == 0 && WATER_REFLECTION_STRENGTH <= 0.0)) return;
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec4 surface = waterSurfaceAtPixel(colortex9, pixel);
    if (surface.a <= 0.0 || any(notEqual(rtWaterAnchor(colortex9, pixel), pixel))) return;
    vec2 uv = gl_FragCoord.xy / vec2(viewWidth, viewHeight);
    vec3 position = waterSurfacePosition(uv, surface.a);
    vec3 reflected = reflect(normalize(position), riverNormal(surface.xy));
    bool submerged = isEyeInWater == 1;
    bool horizontal = imageLoad(colorimg1, pixel).g > 0.0;
    if (horizontal) {
        // Near the horizon an unresolved wave can point a reflected ray through
        // the mean surface. Keep that ray on its original side of open water.
        vec3 up = mat3(gbufferModelView) * vec3(0.0, submerged ? -1.0 : 1.0, 0.0);
        reflected = normalize(reflected + up * max(0.0001 - dot(up, reflected), 0.0));
    }
    float footprint = horizontal && !submerged ? 0.65 * smoothstep(20.0, 36.0, length(position)) : 0.0;
    vec3 colour = riverTraceScene(colortex6, position, reflected, surface.b, submerged, vRiverScatter, footprint);
    fullOut0 = vec4(colour, 1.0);
}
