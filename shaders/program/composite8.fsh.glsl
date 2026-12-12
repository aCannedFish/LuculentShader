#define WL_RAW_RASTER_READ
#define RT_WATER_MATCH_LIGHTING
#define RT_WATER_EXIT_REFRACTION
#define SIMPLE_VARYING in
/* RENDERTARGETS: 7 */
layout(location=0) out vec4 fullOut0;
#include "/lib/water/river_trace.glsl"
#include "/lib/water/dielectric_ray.glsl"
#include "/lib/water_interface.glsl"
#include "/lib/water/window_medium_read.glsl"
uniform sampler2D colortex8;
uniform sampler2D colortex10;
uniform sampler2D depthtex0;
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
    vec2 uv = gl_FragCoord.xy / vec2(viewWidth, viewHeight);
    float opaque = texelFetch(depthtex2, pixel, 0).r;
    float worldZ = opaque < 0.999999 ? -screenToView(uv, opaque).z : far;
    vec4 glass = texelFetch(colortex10, pixel, 0);
    vec3 origin = vec3(0.0);
    vec3 direction = vec3(0.0);
    vec3 exitNormal = vec3(0.0);
    float alpha = 0.0;
    float sky = surface.b;
    float roughness = 0.0;
    int medium = 0;
    int stage = 0;
    float pathError = 0.0;
    vec3 exitView = vec3(0.0);
    // Only a visible glass boundary in direct contact with the incident water
    // can replace the regular water-to-air exit calculation.
    if (glass.a > 0.5 && glass.b > 0.0 && glass.b < worldZ &&
        (surface.a <= 0.0 || glass.b <= surface.a + 0.002)) {
        vec3 front = waterSurfacePosition(uv, glass.b);
        uint octBits = uint(glass.r);
        vec3 n = decodeNormal(vec2(octBits & 1023u, octBits >> 10u) / 1023.0);
        vec3 incident = normalize(front);
        vec3 inside = refract(incident, n, 1.333 / 1.5);
        medium = windowProbeRearFace(front, inside, exitView, exitNormal, stage);
        float cosine = clamp(dot(-incident, n), 0.0, 1.0);
        float cosineAir = sqrt(1.0-(1.0-cosine*cosine)/2.25);
        float recorded = texelFetch(colortex8,pixel,0).a * cosineAir / max(-dot(n,inside),0.001);
        pathError = abs(distance(front,exitView)-recorded);
        if (medium<0 && dot(n,exitNormal)>.997 && pathError < max(.035,.035*recorded)) {
            float fBack = waterDielectricFresnel(clamp(dot(-inside,exitNormal),0.0,1.0),1.5);
            direction = refract(inside,exitNormal,1.5);
            origin = exitView - exitNormal * .008;
            alpha = -(1.0+fBack);
            uint material=uint(glass.g);
            sky=float(material>>12u)/4095.0;
            roughness=float(material&4095u)/4095.0;
            stage=4;
        }
    }
    // QA may observe (medium, stage, pathError, exitView) here without
    // writing scene information into any production input.
    if (alpha==0.0) {
        if (surface.a <= 0.0 || worldZ+max(.002,.0005*surface.a)<surface.a) return;
        origin=waterSurfacePosition(uv,surface.a);
        WaterDielectricRay boundary=waterDielectricRay(normalize(origin),riverNormal(surface.xy),1.333);
        if (boundary.discriminant <= 0.0) return;
        direction=boundary.direction;
        alpha=1.0-boundary.reflectance;
        if (WATER_REFRACTION_STRENGTH<=0.0) {
            vec3 colour=opaque<0.999999 ? texelFetch(colortex15,pixel,0).rgb
                : waterEnvironment(viewToAbsoluteWorld(origin),mat3(gbufferModelViewInverse)*direction,sky,true);
            fullOut0=vec4(colour,alpha);
            return;
        }
    }
    if (dot(direction,direction)<.1) {
        fullOut0=vec4(0.0,0.0,0.0,alpha);
        return;
    }
    int count=roughness>0.2 ? 4 : 1;
    vec3 tangent=safeNormalize(cross(direction,abs(direction.y)>.9 ? vec3(1,0,0) : vec3(0,1,0)),vec3(1,0,0));
    vec3 bitangent=cross(direction,tangent);
    vec3 radiance=vec3(0.0);
    float weight=0.0;
    for (int i=0;i<count;++i) {
        float phase=2.39996323*float(i);
        float cone=roughness*roughness*.32*sqrt(float(i)/4.0);
        vec3 ray=normalize(direction+cone*(cos(phase)*tangent+sin(phase)*bitangent));
        if (count>1 && dot(ray,exitNormal)>=0.0) continue;
        radiance+=riverTraceScene(colortex15,origin,ray,sky,false,vec3(0.0));
        weight+=1.0;
    }
    fullOut0=vec4(radiance/max(weight,1.0),alpha);
}
