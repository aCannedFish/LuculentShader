// Shadow.
#ifndef LIB_SHADOW_GLSL
#define LIB_SHADOW_GLSL
/* 共享 PCSS 近似：遮挡搜索决定半影宽度，接收面斜率补偿避免掠射光的阴影脱离。 */
#include "/lib/lighting/shadow_filter_forward.glsl"

// 单个滤波样本的 RGB 传递。仅在 shadowtex0 显示遮挡时读取类别，未遮挡样本不增加开销。
vec3 shadowSampleTransfer(vec2 sampleUv, float receiver, float depth) {
    if (receiver <= depth) {
        return vec3(1.0);
    }
    vec4 caster = texture(shadowcolor0, sampleUv);
    // 只认 shadow.fsh 写入的类别标记；其余 alpha（含白色清屏值）都是不透明遮挡。
    // Emission belongs to local light transport. An opaque lamp still
    // obstructs the sun, including when a separate wall encloses the lamp.
    // 半透明投影体之后若还有不透明遮挡，则仍为完整阴影。
    if (abs(caster.a - 0.5) < 0.125 && receiver <= texture(shadowtex1, sampleUv).r) {
#if ENABLE_COLOURED_LIGHTING == 0
        return vec3(luma(caster.rgb));
#else
        return caster.rgb;
#endif
    }
    return vec3(0.0);
}

// Compare each of the four native texels on the receiver plane, then interpolate
// visibility and glass transmission with the pixel's continuous bilinear weights.
vec3 stableShadowTransfer(vec2 uv, vec2 centre, float receiver, vec2 gradient) {
    ivec2 size = textureSize(shadowtex0, 0);
    vec2 p = uv * vec2(size) - 0.5;
    ivec2 base = ivec2(floor(p));
    vec2 f = fract(p);
    vec3 transfer[4];
    for (int i = 0; i < 4; ++i) {
        ivec2 pixel = clamp(base + ivec2(i & 1, i >> 1), ivec2(0), size - 1);
        vec2 sampleUv = (vec2(pixel) + 0.5) / vec2(size);
        transfer[i] = shadowSampleTransfer(sampleUv, receiver + dot(gradient, sampleUv - centre),
            texelFetch(shadowtex0, pixel, 0).r);
    }
    return mix(mix(transfer[0], transfer[1], f.x), mix(transfer[2], transfer[3], f.x), f.y);
}

vec3 getSurfaceShadowFactor(vec4 shadowClipPos, vec3 normalView, float viewDistance,
                            float lightmapY) {
#if SIMPLE_DIMENSION != 0
    return vec3(1.0);
#else
#if ENABLE_SHADOWS == 0
    return vec3(1.0);
#else
    vec3 uv;
    vec2 gradient;
    float receiver;
    float fade;
    float distortion;
    // Keep derivatives outside the SIMPLE_VARYING exposure branch. A surface receiving
    // no direct sky light cannot use solar visibility in either diffuse or GGX.
    bool prepared = prepareDirectionalShadow(shadowClipPos, normalView, viewDistance,
                                             uv, gradient, receiver, fade, distortion);
#if DEBUG_VIEW == 0
    if (lightmapLevel(lightmapY) <= 0.60) {
        return vec3(1.0);
    }
#endif
    if (!prepared) {
        return vec3(1.0);
    }
    float texel = 1.0 / shadowTextureResolution();
#if SHADOW_SOFTNESS == 0
    vec3 transfer = stableShadowTransfer(uv.xy, uv.xy, receiver, gradient);
#else
    const int blockerSamples = SHADOW_SOFTNESS == 1 ? 5 : 9;
    const int filterSamples = SHADOW_SOFTNESS == 1 ? 8 : 12;
    float blockerSum = 0.0;
    float blockers = 0.0;
    float searchRadius = texel * (4.0 + 4.0 * float(SHADOW_SOFTNESS));
    for (int index = 0; index < blockerSamples; index++) {
        vec2 offset = index == 0 ? vec2(0.0)
            : shadowDiskOffset(index - 1, blockerSamples - 1) * searchRadius;
        vec2 sampleUv = shadowTexelCenter(uv.xy + offset);
        float centerDepth = texture(shadowtex0, sampleUv).r - dot(gradient, sampleUv - uv.xy);
        if (centerDepth < receiver) {
            blockerSum += centerDepth;
            blockers += 1.0;
        }
    }
    float separation = blockers > 0.0
        ? shadowDepthToBlocks(max(receiver - blockerSum / blockers, 0.0)) : 0.0;
    float radius = shadowFilterRadius(separation, distortion);
    vec3 transfer = vec3(0.0);
    for (int index = 0; index < filterSamples; index++) {
        vec2 sampleUv = uv.xy + shadowDiskOffset(index, filterSamples) * radius;
        transfer += stableShadowTransfer(sampleUv, uv.xy, receiver, gradient);
    }
    transfer /= float(filterSamples);
#endif
    return mix(vec3(1.0), transfer, fade);
#endif
#endif
}

// Other geometry retains its existing entry point and full shadow evaluation.
vec3 getShadowFactor(vec4 shadowClipPos, vec3 normalView, float viewDistance) {
    return getSurfaceShadowFactor(shadowClipPos, normalView, viewDistance, 1.0);
}

#endif
