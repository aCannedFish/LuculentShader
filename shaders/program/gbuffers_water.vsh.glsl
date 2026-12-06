#define WL_RAW_RASTER_READ
#define SIMPLE_VARYING out

in vec3 vaPosition;
in vec4 vaColor;
in vec3 vaNormal;
in vec2 vaUV0;
in ivec2 vaUV2;
#include "/lib/core/vertex_input.glsl"
uniform mat4 modelViewMatrix;
uniform mat4 projectionMatrix;
uniform mat3 normalMatrix;
in vec3 mc_Entity;

#include "/lib/surface/vertex_transform.glsl"

#if GI_QUALITY == 1 && RT_OPTICS_STRIDE > 1 && DEBUG_VIEW == 0
#define RT_TRANS_GI_VERTEX_GATHER
#endif

#ifdef RT_TRANS_GI_VERTEX_GATHER
#include "/lib/lighting/local_volume.glsl"
#include "/lib/lighting/local_irradiance.glsl"
out vec3 vTranslucentIrradiance[6];
#endif

// Use the position submitted by the fluid or block renderer. All wave
// motion belongs to the shading normal, including at banks and waterfalls.
void main() {
    float alias = mc_Entity.x;
    if (alias >= 6000.0 && alias <= 6010.0) {
        alias = alias == 6000.0 || alias == 6003.0 || alias == 6010.0 ? 101.0 : 102.0;
    }
    transformGBuffersVertex(vaPosition + nativeModelOffset(), vaNormal, vaUV0,
        (vec2(vaUV2) + 8.0) / 256.0, vaColor, vec2(alias, mc_Entity.y));
#ifdef RT_TRANS_GI_VERTEX_GATHER
    vec3 receiver = normalize(mat3(gbufferModelViewInverse) * vNormalView);
    rtGiAtVertex(vViewPos, receiver, vTranslucentIrradiance);
#endif
}
