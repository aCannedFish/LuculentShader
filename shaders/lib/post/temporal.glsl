// 原生分辨率 TAA：无抖动重投影、逐纹素深度拒绝及 YCoCg 方差裁切。
// 水和玻璃的光学记录都在 B 通道保存线性视图深度，A 通道标记是否有表面。
bool postOpticalDepthMatch(vec4 surface, float viewDepth) {
    float tolerance = max(0.000002, viewDepth * 0.00002);
    return surface.a > 0.5 && abs(surface.b - viewDepth) <= tolerance;
}

// depthtex1 包含先绘制的实心手持物，depthtex2 在手持物之前保存。
// 对后绘制的近景保留原分类，用当前水或玻璃的前表面深度确认世界层。
bool postOpticalHistoryHand(ivec2 pixel, float depth) {
    if (depth >= 0.56 || texelFetch(depthtex2, pixel, 0).r <= depth + 0.00001) return false;
    if (depth == texelFetch(depthtex1, pixel, 0).r) return true;
    float viewDepth = postLinearDepth(depth);
    return !(postOpticalDepthMatch(texelFetch(colortex9, pixel, 0), viewDepth)
        || postOpticalDepthMatch(texelFetch(colortex10, pixel, 0), viewDepth));
}

vec3 postToYCoCg(vec3 color) {
    return vec3(dot(color, vec3(0.25, 0.5, 0.25)),
        (color.r - color.b) * 0.5, dot(color, vec3(-0.25, 0.5, -0.25)));
}

vec3 postFromYCoCg(vec3 color) {
    return vec3(color.x + color.y - color.z, color.x + color.z,
        color.x - color.y - color.z);
}

// 逐个检验双线性足迹；轮廓之外的历史不能混入本次插值。
bool postReadHistory(vec2 uv, float expectedDepth, float backgroundDepth, bool sky, bool hand, out vec3 color) {
    ivec2 size = textureSize(colortex13, 0);
    vec2 position = uv * vec2(size) - 0.5;
    ivec2 base = ivec2(floor(position));
    vec2 fraction = fract(position);
    vec3 sum = vec3(0.0);
    float total = 0.0;
    float primaryCoverage = 0.0;
    for (int y = 0; y < 2; ++y) {
        for (int x = 0; x < 2; ++x) {
            ivec2 pixel = base + ivec2(x, y);
            if (any(lessThan(pixel, ivec2(0))) || any(greaterThanEqual(pixel, size))
                || postReservedPixel(pixel)) {
                continue;
            }
            vec4 sampleValue = texelFetch(colortex13, pixel, 0);
            float depth = abs(sampleValue.a);
            bool sameLayer = sky ? depth == 0.0 : depth > 0.0
                && (sampleValue.a < 0.0) == hand
                && abs(depth - expectedDepth) < max(0.08, expectedDepth * 0.015);
            bool background = backgroundDepth >= 0.0 && sampleValue.a >= 0.0
                && (backgroundDepth == 0.0 ? depth == 0.0
                    : depth > 0.0 && abs(depth - backgroundDepth) < max(0.08, backgroundDepth * 0.015));
            if ((!sameLayer && !background) || any(isnan(sampleValue)) || any(isinf(sampleValue))) {
                continue;
            }
            vec2 weights = mix(1.0 - fraction, fraction, vec2(x, y));
            float weight = weights.x * weights.y;
            sum += max(sampleValue.rgb, vec3(0.0)) * weight;
            total += weight;
            if (sameLayer) primaryCoverage += weight;
        }
    }
    color = sum / max(total, EPSILON);
    return total > 0.25 && primaryCoverage > 0.05;
}

// 静止镜头的轮廓像素可同时覆盖远近两个表面。发生深度切换时，只在
// 本帧解抖足迹内仍有相同深度时复用上一帧覆盖率，避开手持层与遮挡变化。
bool postReadStationaryEdge(ivec2 pixel, ivec2 base, vec2 fraction, out vec3 color) {
    if (postReservedPixel(pixel)) return false;
    vec4 history = texelFetch(colortex13, pixel, 0);
    if (history.a < 0.0 || any(isnan(history)) || any(isinf(history))) return false;
    ivec2 last = textureSize(depthtex0, 0) - 1;
    for (int i = 0; i < 4; ++i) {
        ivec2 corner = ivec2(i & 1, i >> 1);
        vec2 weight = mix(1.0 - fraction, fraction, vec2(corner));
        if (weight.x * weight.y < 0.005) continue;
        ivec2 tap = clamp(base + corner, ivec2(0), last);
        float depth = texelFetch(depthtex0, tap, 0).r;
        if (postOpticalHistoryHand(tap, depth)) continue;
        bool sky = depth >= 0.999999;
        float linearDepth = sky ? 0.0 : postLinearDepth(depth);
        if (sky != (history.a == 0.0)
            || abs(linearDepth - history.a) > max(0.08, history.a * 0.015)) continue;
        color = max(history.rgb, vec3(0.0));
        return true;
    }
    return false;
}

// 手持层独立保存历史。检查它周围的世界轮廓时使用同像素的原生世界深度。
float postWorldSampleDepth(ivec2 pixel) {
    float depth = texelFetch(depthtex0, pixel, 0).r;
    if (postOpticalHistoryHand(pixel, depth)) {
        return texelFetch(depthtex2, pixel, 0).r;
    }
    return depth;
}

// 邻域内有遮挡边界时，覆盖率随近物运动；远层提供轮廓另一侧的颜色。
// 原生深度在投影平面内线性变化，成对采样可排除倾斜地面和掠射水面。
vec2 postDepthEndpoints(ivec2 pixel, ivec2 last, float centre) {
    const ivec2 directions[4] = ivec2[4](ivec2(1, 0), ivec2(0, 1), ivec2(1, 1), ivec2(1, -1));
    vec2 endpoints = vec2(centre);
    float curvature = 0.0;
    for (int i = 0; i < 4; ++i) {
        float a = postWorldSampleDepth(clamp(pixel + directions[i], ivec2(0), last));
        float b = postWorldSampleDepth(clamp(pixel - directions[i], ivec2(0), last));
        endpoints = vec2(min(endpoints.x, min(a, b)), max(endpoints.y, max(a, b)));
        curvature = max(curvature, abs((a - centre) + (b - centre)));
    }
    return curvature > max(0.0000002, (endpoints.y - endpoints.x) * 0.1) ? endpoints : vec2(centre);
}

// A receding foreground may still contribute legitimate subpixel coverage.
// Remove weak trails only from the displayed colour and preserve the
// accumulated silhouette in history for its next reprojection.
vec3 postWeakTrailCorrection(vec3 current, vec3 resolved, float minimumY, float maximumY) {
    float currentY = postToYCoCg(current / (1.0 + luma(current))).x;
    float resolvedY = postToYCoCg(resolved / (1.0 + luma(resolved))).x;
    float contrast = resolvedY < currentY ? currentY - minimumY : maximumY - currentY;
    float coverage = abs(resolvedY - currentY) / max(contrast, 0.001);
    float blend = (1.0 - smoothstep(0.16, 0.25, coverage))
        * smoothstep(0.0, 0.02, coverage) * smoothstep(0.004, 0.02, contrast);
    return (current - resolved) * blend;
}

// The depth search includes eight neighbours, while the actual colour
// reconstruction uses only four taps. A near surface seen elsewhere in the
// search cannot justify a trail on a fully uncovered background pixel.
bool postUncoveredFootprint(ivec2 base, vec2 fraction, ivec2 last, float boundary) {
    for (int i = 0; i < 4; ++i) {
        ivec2 corner = ivec2(i & 1, i >> 1);
        vec2 weight = mix(1.0 - fraction, fraction, vec2(corner));
        if (weight.x * weight.y < 0.005) continue;
        if (postWorldSampleDepth(clamp(base + corner, ivec2(0), last)) <= boundary) return false;
    }
    return true;
}

vec3 postTemporalResolve(ivec2 pixel, vec2 uv, bool valid, out float storedDepth, out vec3 displayCorrection) {
    displayCorrection = vec3(0.0);
    float depth = texelFetch(depthtex0, pixel, 0).r;
    bool sky = depth >= 0.999999;
    bool hand = postOpticalHistoryHand(pixel, depth);
    storedDepth = sky ? 0.0 : postLinearDepth(depth) * (hand ? -1.0 : 1.0);
    vec3 centre = max(texelFetch(colortex0, pixel, 0).rgb, vec3(0.0));
#if ENABLE_TAA == 0 || DEBUG_VIEW != 0
    return centre;
#else
    vec2 sampleAt = vec2(pixel) + postJitter(frameCounter) * vec2(textureSize(colortex0, 0));
    ivec2 base = ivec2(floor(sampleAt));
    vec2 fraction = fract(sampleAt);
    vec3 current = vec3(0.0);
    ivec2 last = textureSize(colortex0, 0) - 1;
    for (int i = 0; i < 4; ++i) {
        ivec2 corner = ivec2(i & 1, i >> 1);
        vec2 weight = mix(1.0 - fraction, fraction, vec2(corner));
        current += texelFetch(colortex0, clamp(base + corner, ivec2(0), last), 0).rgb * weight.x * weight.y;
    }
    centre = max(current, vec3(0.0));
    if (!valid || lightningPulse(lightningState()) > 0.015) {
        return centre;
    }
    vec3 previous = postPreviousPosition(uv, depth);
    float backgroundDepth = -1.0;
    bool uncovered = false;
    vec2 resolution = vec2(textureSize(colortex0, 0));
    bool moving = length(cameraPosition - previousCameraPosition) > 0.0001
        || length((uv - previous.xy) * resolution) >= 0.05;
    if (hand) {
        previous = vec3(uv, abs(storedDepth));
    } else if (moving) {
        vec2 endpoints = postDepthEndpoints(pixel, last, depth);
        float closest = postLinearDepth(endpoints.x);
        float farthest = postLinearDepth(endpoints.y);
        if (farthest - closest > max(0.08, closest * 0.025)) {
            sky = false;
            storedDepth = closest;
            previous = postPreviousPosition(uv, endpoints.x);
            vec3 previousFar = postPreviousPosition(uv, endpoints.y);
            backgroundDepth = endpoints.y >= 0.999999 ? 0.0 : previousFar.z;
            if (length((previous.xy - previousFar.xy) * resolution) > 0.55) {
                uncovered = postUncoveredFootprint(base, fraction, last, mix(endpoints.x, endpoints.y, 0.5));
            }
        }
    }
    if (any(lessThan(previous.xy, vec2(0.0))) || any(greaterThan(previous.xy, vec2(1.0)))) {
        return centre;
    }
    ivec2 size = textureSize(colortex0, 0);
    float velocity = length((uv - previous.xy) * vec2(size));
    vec3 history;
    if (!postReadHistory(previous.xy, previous.z, backgroundDepth, sky, hand, history)) {
        if (hand || velocity >= 0.05 || length(cameraPosition - previousCameraPosition) > 0.0001
            || !postReadStationaryEdge(pixel, base, fraction, history)) return centre;
    }

    vec3 low = vec3(1e20);
    vec3 high = vec3(-1e20);
    vec3 mean = vec3(0.0);
    vec3 moment = vec3(0.0);
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            ivec2 tap = clamp(pixel + ivec2(x, y), ivec2(0), size - 1);
            vec3 value = max(texelFetch(colortex0, tap, 0).rgb, vec3(0.0));
            value = postToYCoCg(value / (1.0 + luma(value)));
            low = min(low, value);
            high = max(high, value);
            mean += value;
            moment += value * value;
        }
    }
    mean /= 9.0;
    vec3 deviation = sqrt(max(moment / 9.0 - mean * mean, vec3(0.0)));
    vec3 extent = max(deviation * 1.5, (high - low) * 0.05);
    vec3 compressed = history / (1.0 + luma(history));
    vec3 clipped = clamp(postToYCoCg(compressed), max(low, mean - extent), min(high, mean + extent));
    history = max(postFromYCoCg(clipped), vec3(0.0));
    history /= max(1.0 - luma(history), 0.0001);

    // 以被邻域裁去的历史量判断反应性，子像素覆盖变化仍能正常累积。
    float rejection = length(compressed - postFromYCoCg(clipped));
    float weight = TAA_HISTORY_WEIGHT * exp(-rejection * 8.0) / (1.0 + velocity * 0.04);
    if (texelFetch(colortex9, pixel, 0).a > 0.5) {
        weight = min(weight, 0.75);
    }
    if (hand) {
        weight = min(weight, 0.65);
    }
    // 亮度加权的 HDR 混合抑制极亮样本，历史仍以未经曝光的线性颜色保存。
    float currentWeight = (1.0 - weight) / (1.0 + luma(centre));
    float historyWeight = weight / (1.0 + luma(history));
    vec3 resolved = (centre * currentWeight + history * historyWeight) / (currentWeight + historyWeight);
    if (uncovered) {
        displayCorrection = postWeakTrailCorrection(centre, resolved, low.x, high.x);
    }
    return resolved;
#endif
}
