// 白平衡在 HDR 空间调整，先后统一亮度，避免温度滑块同时改变曝光。
vec3 postWhiteBalance(vec3 color) {
    vec3 balance = exp2(vec3(0.18, 0.02, -0.18) * WHITE_BALANCE);
    vec3 result = color * balance;
    return result * luma(color) / max(luma(result), EPSILON);
}

// Map scene luminance in stops. The asymptotic shoulder retains separation
// among sunlit stone, clouds and bright emissive surfaces.
float duskFilmResponse(float luminance) {
    float stops = log2(max(luminance, 0.000001) / 0.18);
    return 1.0 / (1.0 + 2.85 * exp2(-1.34 * stops));
}

// Slate-blue shade, warm sun and a quieter yellow-green leaf response. Limit
// split toning on strongly coloured lamps so their physical hue stays legible.
vec3 duskFilmColour(vec3 colour) {
    float y = luma(colour);
    float peak = max(colour.r, max(colour.g, colour.b));
    float saturation = (peak - min(colour.r, min(colour.g, colour.b))) / max(peak, 0.0001);
    float shade = (1.0 - smoothstep(0.035, 0.33, y)) * (1.0 - 0.65 * saturation);
    float sun = smoothstep(0.23, 0.72, y) * (1.0 - 0.78 * smoothstep(0.78, 0.99, y));
    vec3 balanced = colour * mix(vec3(1.0), vec3(0.76, 1.035, 1.24), shade)
        * mix(vec3(1.0), vec3(1.14, 1.025, 0.79), sun * (1.0 - 0.70 * saturation));
    float green = max(colour.g - max(colour.r, colour.b), 0.0);
    balanced += green * vec3(0.12, -0.055, 0.065);
    balanced *= y / max(luma(balanced), 0.000001);
    float chroma = 1.01 - 0.22 * shade - 0.20 * smoothstep(0.64, 0.97, y);
    return mix(vec3(y), balanced, chroma);
}

// 保持亮度的冷暗暖亮分离，配合肩部压缩形成较柔和的电影调色。
vec3 postColorGrade(vec3 color) {
#if COLOR_GRADE == 0
    return color;
#elif COLOR_GRADE == 3
    return mix(color, duskFilmColour(color), COLOR_GRADE_STRENGTH);
#elif COLOR_GRADE == 1
    return mix(color, gradeNaturalColor(color), COLOR_GRADE_STRENGTH);
#else
    float luminance = luma(color);
    float shadow = 1.0 - smoothstep(0.02, 0.40, luminance);
    float highlight = smoothstep(0.25, 0.85, luminance);
    vec3 balance = mix(vec3(1.0), vec3(0.88, 1.015, 1.10), shadow);
    balance *= mix(vec3(1.0), vec3(1.08, 1.015, 0.90), highlight);
    vec3 graded = color * balance;
    graded *= luminance / max(luma(graded), EPSILON);
    graded = mix(graded, vec3(luminance), highlight * 0.12);
    return mix(color, graded, COLOR_GRADE_STRENGTH);
#endif
}
