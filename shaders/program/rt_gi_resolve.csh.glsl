// Lift the diffuse bounce back onto the current geometric plane. Using
// view-space positions avoids pulling foreground light across silhouettes.
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/rt/terrain_lighting_data.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);

#if GI_QUALITY > 0 && DEBUG_VIEW == 0
layout(rgba16f) uniform readonly image2D rtScreenBounceImage;
layout(rgba16f) uniform writeonly image2D rtTerrainIndirectImage;
uniform sampler2D colortex8;
uniform sampler2D colortex15;
uniform sampler2D colortex0;
uniform sampler2D depthtex0;
uniform sampler2D depthtex2;

vec4 rtResolveBounce(ivec2 pixel, ivec2 size) {
    vec4 here = texelFetch(colortex8, pixel, 0);
    vec3 plane = wlUnpackTerrainNormal(uint(here.w) & 0xfffffu);
    vec3 viewPlane = mat3(gbufferModelView) * plane;
    ivec2 last = imageSize(rtScreenBounceImage) - 1;
    vec4 sum = vec4(0.0);
    float total = 0.0;
    vec2 origin = 0.5 * vec2(pixel);
    float footprint = max(0.01, -here.z / float(size.y));
    // A separable tent over the four phases gives each the same
    // aggregate weight on a plane, including even output pixels.
    for (int i = 0; i < 16; ++i) {
        ivec2 cell = clamp((pixel >> 1) + ivec2(i & 3, i >> 2) - 1, ivec2(0), last);
        vec2 offset = abs(vec2(cell) - origin);
        if (max(offset.x,offset.y) >= 2.0) continue;
        vec4 raw = imageLoad(rtScreenBounceImage, cell);
        if (raw.a < 0.0) continue;
        vec4 other = texelFetch(colortex8, min(cell * 2, size - 1), 0);
        vec3 normal = wlUnpackTerrainNormal(uint(other.w) & 0xfffffu);
        float separation = abs(dot(viewPlane, other.xyz - here.xyz));
        float agreement = smoothstep(0.8, 0.98, dot(plane, normal));
        float weight = agreement * (1.0 - smoothstep(0.012, min(0.16, 0.018 + footprint), separation));
        weight *= 1.0 - smoothstep(0.08 + 6.0 * footprint, 0.25 + 12.0 * footprint,
                                   abs(other.z - here.z));
        weight *= (2.0 - offset.x) * (2.0 - offset.y);
        sum += raw * weight;
        total += weight;
    }
    return sum / max(total, 0.001);
}
#endif

void main() {
#if GI_QUALITY > 0 && DEBUG_VIEW == 0
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    ivec2 size = imageSize(rtTerrainIndirectImage);
    if (any(greaterThanEqual(pixel, size))) return;
    vec4 value = vec4(0.0);
    bool hand = texelFetch(depthtex0, pixel, 0).r != texelFetch(depthtex2, pixel, 0).r;
    float tag = hand ? texelFetch(colortex15, pixel, 0).a : texelFetch(colortex0, pixel, 0).a;
    if (wlHasTerrainLight(tag))
        value = rtResolveBounce(pixel, size);
    imageStore(rtTerrainIndirectImage, pixel, value);
#endif
}
