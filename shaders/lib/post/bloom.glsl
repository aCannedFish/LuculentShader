// 四级 HDR 泛光。低频层打包到同一附件，各级边界独立钳制。
#ifndef LIB_POST_BLOOM_GLSL
#define LIB_POST_BLOOM_GLSL

vec2 bloomSize() {
#if BLOOM_RESOLUTION == 0
    return max(floor(vec2(viewWidth, viewHeight) * 0.5), vec2(1.0));
#else
    return vec2(viewWidth, viewHeight);
#endif
}

vec3 extractBloom(vec3 color) {
    float brightness = luma(max(color, vec3(0.0)));
    float knee = max(BLOOM_THRESHOLD * 0.5, 0.001);
    float soft = clamp(brightness - BLOOM_THRESHOLD + knee, 0.0, 2.0 * knee);
    soft = soft * soft / (4.0 * knee);
    float energy = min(max(soft, brightness - BLOOM_THRESHOLD), 6.0);
    return color * max(energy, 0.0) / max(brightness, EPSILON);
}

// 先阈值、后平均，保留单纹素光源。高亮限制在提取时执行。
vec3 prefilterBloom(sampler2D source, vec2 uv) {
#if ENABLE_BLOOM == 0
    return vec3(0.0);
#elif BLOOM_RESOLUTION == 0
    ivec2 sourceSize = textureSize(source, 0);
    ivec2 targetSize = ivec2(bloomSize());
    vec3 sum = vec3(0.0);
    if (all(equal(sourceSize, 2 * targetSize))) {
        vec2 size = vec2(viewWidth, viewHeight);
        vec2 offset = 0.25 / bloomSize();
        for (int y = 0; y < 2; ++y) {
            for (int x = 0; x < 2; ++x) {
                vec2 tap = clamp(uv + (vec2(x, y) * 2.0 - 1.0) * offset,
                    0.5 / size, 1.0 - 0.5 / size);
                sum += extractBloom(textureLod(source, tap, 0.0).rgb);
            }
        }
        return sum * 0.25;
    }

    // 奇数视口的足迹会越过源纹素边界。先提取每个原生纹素的
    // 亮部，再按覆盖面积平均，避免双线性采样在阈值前稀释光源。
    ivec2 pixel = clamp(ivec2(uv * vec2(targetSize)), ivec2(0), targetSize - 1);
    ivec2 lower = pixel * sourceSize;
    ivec2 upper = lower + sourceSize;
    ivec2 first = lower / targetSize;
    ivec2 end = (upper + targetSize - 1) / targetSize;
    for (int y = first.y; y < end.y; ++y) {
        for (int x = first.x; x < end.x; ++x) {
            ivec2 tap = ivec2(x, y);
            ivec2 overlap = min(upper, (tap + 1) * targetSize) - max(lower, tap * targetSize);
            float weight = float(overlap.x) * float(overlap.y);
            sum += extractBloom(texelFetch(source, tap, 0).rgb) * weight;
        }
    }
    return sum / (float(sourceSize.x) * float(sourceSize.y));
#else
    return extractBloom(textureLod(source, uv, 0.0).rgb);
#endif
}

// 0 为基础视口；1/2/3 在另一附件打包为 1/2、1/4、1/8 尺寸。
vec4 postBloomRect(int level) {
    vec2 size = bloomSize();
    vec2 halfSize = max(floor(size * 0.5), vec2(1.0));
    vec2 quarterSize = max(floor(size * 0.25), vec2(1.0));
    if (level == 1) {
        return vec4(vec2(0.0), halfSize);
    }
    if (level == 2) {
        return vec4(halfSize.x, 0.0, quarterSize);
    }
    if (level == 3) {
        return vec4(halfSize.x, quarterSize.y, max(floor(size * 0.125), vec2(1.0)));
    }
    return vec4(vec2(0.0), size);
}

int postBloomLevel(vec2 pixel) {
    for (int level = 1; level <= 3; ++level) {
        vec4 rectangle = postBloomRect(level);
        if (all(greaterThanEqual(pixel, rectangle.xy))
            && all(lessThan(pixel, rectangle.xy + rectangle.zw))) {
            return level;
        }
    }
    return 0;
}

vec3 postBloomSample(sampler2D source, vec2 pixel, vec4 rectangle) {
    // Integer fetches give every bloom attachment the same interpolation,
    // including loaders that bind the scene buffers with nearest filtering.
    ivec2 low = ivec2(rectangle.xy);
    ivec2 high = low + ivec2(rectangle.zw) - 1;
    vec2 coord = clamp(pixel - 0.5, vec2(low), vec2(high));
    ivec2 base = ivec2(floor(coord));
    ivec2 next = min(base + 1, high);
    vec2 f = fract(coord);
    vec3 a = mix(texelFetch(source, base, 0).rgb, texelFetch(source, ivec2(next.x, base.y), 0).rgb, f.x);
    vec3 b = mix(texelFetch(source, ivec2(base.x, next.y), 0).rgb, texelFetch(source, next, 0).rgb, f.x);
    return mix(a, b, f.y);
}

// 成对双线性采样覆盖 2×2 块；低频层完整覆盖其源足迹，避免跳过细小亮部。
vec3 postBloomDownsample(sampler2D source, vec2 pixel, int level) {
#if ENABLE_BLOOM == 0
    return vec3(0.0);
#else
    vec4 rectangle = postBloomRect(level);
    vec2 sourcePosition = (pixel - rectangle.xy) / rectangle.zw * bloomSize();
    vec2 footprint = bloomSize() / rectangle.zw;
    // 奇数尺寸的实际缩放略大于 2^level；按真实足迹取上整，避免采样间隙吞掉细光源。
    int count = max(int(ceil(max(footprint.x, footprint.y) * 0.5)), 1);
    vec3 sum = vec3(0.0);
    for (int y = 0; y < count; ++y) {
        for (int x = 0; x < count; ++x) {
            vec2 offset = ((vec2(x, y) + 0.5) / float(count) - 0.5) * footprint;
            sum += postBloomSample(source, sourcePosition + offset, postBloomRect(0));
        }
    }
    return sum / float(count * count);
#endif
}

// Integrate every texel of a separable Gaussian. Radius changes its variance;
// widely spaced taps would split a small bright source into distinct copies.
vec3 postBloomFilter(sampler2D source, vec2 pixel, vec4 rectangle, vec2 axis) {
#if ENABLE_BLOOM == 0
    return vec3(0.0);
#else
    ivec2 centre = ivec2(pixel);
    ivec2 low = ivec2(rectangle.xy);
    ivec2 high = low + ivec2(rectangle.zw) - 1;
    float sigma = clamp(BLOOM_RADIUS * min(viewWidth, viewHeight) / 720.0, 0.85, 3.1);
    vec3 sum = texelFetch(source, centre, 0).rgb;
    float total = 1.0;
    float ratio = exp(-0.5 / (sigma * sigma));
    float decay = ratio * ratio;
    float weight = 1.0;
    for (int tap = 1; tap <= 8; ++tap) {
        weight *= ratio;
        ratio *= decay;
        ivec2 offset = ivec2(axis) * tap;
        sum += weight * (texelFetch(source, clamp(centre + offset, low, high), 0).rgb
            + texelFetch(source, clamp(centre - offset, low, high), 0).rgb);
        total += 2.0 * weight;
    }
    return sum / total;
#endif
}

// 各层权重和为一，散射只分配光晕宽度，不额外增加总能量倍率。
vec3 postBloomCombine(sampler2D base, sampler2D pyramid, vec2 uv) {
    vec3 nearGlow = postBloomSample(base, uv * bloomSize(), postBloomRect(0));
    vec3 wideGlow = nearGlow * 0.35;
    const float weights[3] = float[3](0.30, 0.22, 0.13);
    for (int level = 1; level <= 3; ++level) {
        vec4 rectangle = postBloomRect(level);
        if (any(greaterThan(rectangle.xy + rectangle.zw, bloomSize()))) {
            wideGlow += nearGlow * weights[level - 1];
            continue;
        }
        wideGlow += postBloomSample(pyramid, rectangle.xy + uv * rectangle.zw, rectangle)
            * weights[level - 1];
    }
    return mix(nearGlow, wideGlow, BLOOM_SCATTER);
}
#endif
