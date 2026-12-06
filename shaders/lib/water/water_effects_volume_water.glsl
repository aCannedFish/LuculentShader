// Water effects for volume water.
#ifndef LIB_WATER_EFFECTS_GLSL
#define LIB_WATER_EFFECTS_GLSL

/* 水面局部光照与 GGX 高光；只供片元阶段使用。 */
#include "/lib/water/water_lighting_volume_water.glsl"

#include "/lib/water/river_medium.glsl"

vec3 waterSunDirection() {
    return normalize(refract(-getSunDirWorld(), vec3(0.0, 1.0, 0.0), 1.0 / 1.333));
}

// Shadow transmission at the entry point or along the submerged segment.
float waterSunVisibility(vec3 worldPosition, float softness) {
#if ENABLE_SHADOWS == 0
    return 1.0;
#else
    vec4 projected = shadowProjection * shadowModelView
                   * vec4(worldPosition - cameraPosition, 1.0);
    vec3 clip = projected.xyz / max(projected.w, EPSILON);
    vec3 coordinate = distortShadow(clip) * 0.5 + 0.5;
    if (any(lessThan(coordinate, vec3(0.0))) || any(greaterThan(coordinate, vec3(1.0)))) {
        return 0.0;
    }
    float receiver = coordinate.z - 0.00015;
    if (softness <= 0.0) {
        return filteredShadowVisibility(shadowtex1, coordinate.xy, receiver);
    }
    // 宽核的每个采样仍执行真实纹素上的双线性比较，不重新划分阴影网格。
    float distortion = (1.0 - SHADOW_MAP_BIAS) + length(clip.xy) * SHADOW_MAP_BIAS;
    float radius = softness * 0.5 * abs(shadowProjection[0][0]) / max(distortion, 0.05);
    radius = min(radius, 3.0 / shadowTextureResolution());
    float visibility = 0.0;
    for (int x = 0; x < 2; x++) {
        for (int y = 0; y < 2; y++) {
            vec2 offset = (vec2(float(x), float(y)) * 2.0 - 1.0) * radius;
            visibility += filteredShadowVisibility(shadowtex1, coordinate.xy + offset, receiver);
        }
    }
    return visibility * 0.25;
#endif
}

// 深度几何的导数保留水底与池壁的朝向，无需增加不透明法线附件。
// 水面限制水内光程；临界角窗口在最终界面合成中单独处理。
float underwaterVisiblePath(vec2 uv, float opaqueDepth, float surfaceDepth, float eyeDepth) {
    vec3 geometry = screenToView(uv, opaqueDepth < 0.999999 ? opaqueDepth : 0.5);
    float distance = opaqueDepth < 0.999999 ? length(geometry) : far;
    // Match the final medium pass for vertical outlets, falling water and
    // the native underside as well as flat open surfaces.
    if (surfaceDepth > 0.001 && (opaqueDepth >= 0.999999 || surfaceDepth < -geometry.z)) {
        return min(distance, length(waterSurfacePosition(uv, surfaceDepth)));
    }
    return distance;
}

// 双瓣 Henyey–Greenstein 相函数：窄前向瓣提供朝阳的亮度，宽瓣保留侧向雾光。
// 光束的边界由真实阴影积分形成，不能在太阳周围绘制人为的角向条纹。
float waterScatteringPhase(float cosine) {
    float c = clamp(cosine, -1.0, 1.0);
    float narrow = (1.0 - 0.76 * 0.76)
        / pow(max(1.0 + 0.76 * 0.76 - 2.0 * 0.76 * c, 0.001), 1.5);
    float broad = (1.0 - 0.42 * 0.42)
        / pow(max(1.0 + 0.42 * 0.42 - 2.0 * 0.42 * c, 0.001), 1.5);
    return (narrow * 0.65 + broad * 0.35) / (4.0 * PI);
}

// 水面以上的遮挡沿折射方向回溯到入水点；水内遮挡继续使用原生深度。
// 避免用空气中的太阳方向在水下平移树影，使光束与折射后的太阳中心错位。
float waterSubmergedVisibility(vec3 position, float waterHeight, float incident) {
    if (incident <= 0.0) return 0.0;
    vec4 projected = shadowProjection * shadowModelView * vec4(position - cameraPosition, 1.0);
    vec3 coordinate = distortShadow(projected.xyz / max(projected.w, EPSILON)) * 0.5 + 0.5;
    if (any(lessThan(coordinate, vec3(0.0))) || any(greaterThan(coordinate, vec3(1.0)))) {
        return incident;
    }
    vec2 pixel = shadowTexelCenter(coordinate.xy);
    float depthSample = texture(shadowtex1, pixel).r;
    if (depthSample >= 0.999999) return incident;
    vec4 caster = shadowProjectionInverse
        * vec4(undistortShadow(pixel * 2.0 - 1.0), depthSample * 2.0 - 1.0, 1.0);
    vec3 world = (shadowModelViewInverse * (caster / max(caster.w, EPSILON))).xyz + cameraPosition;
    float submerged = 1.0 - smoothstep(waterHeight - 0.06, waterHeight + 0.06, world.y);
    return incident * mix(1.0, waterSunVisibility(position, 0.025), submerged);
}

#include "/lib/water_entry_grid.glsl"
vec2 volumeSize();
uniform sampler2D colortex4;

// Trace back from this scattering point to its own entry on the moving
// interface. Interpolate the sun disk visibility there, retaining occluders
// inside the water. Outside the patch, use the native directional shadow.
float waterSegmentSun(vec3 point, float height, vec3 flatRay, out vec3 incoming, out float entryHeight) {
    vec2 size = volumeSize();
    float spacing = entryGridSpacing(size);
    vec2 start = entryGridOrigin(size, spacing);
    incoming = flatRay;
    entryHeight = height;
    vec2 entry = point.xz - incoming.xz * max(height-point.y, 0.0) / max(-incoming.y, 0.2);
    vec2 pixel = entry / spacing - start;
    vec2 margin = min(pixel, size - pixel);
    float firstMargin = min(margin.x, margin.y);
    if (firstMargin > 1.5) {
        vec4 surface = textureLod(colortex4, pixel / vec2(viewWidth,viewHeight), 0.0);
        vec2 d = surface.xy;
        incoming = vec3(d.x, -sqrt(max(1.0-dot(d,d), 0.04)), d.y);
        entryHeight = cameraPosition.y + surface.a;
        entry = point.xz - incoming.xz * max(entryHeight-point.y,0.0) / max(-incoming.y,0.2);
        pixel = entry / spacing - start;
        margin = min(pixel, size - pixel);
        if (min(margin.x,margin.y) > 1.5) {
            surface = textureLod(colortex4, pixel / vec2(viewWidth,viewHeight), 0.0);
            d = surface.xy;
            incoming = vec3(d.x, -sqrt(max(1.0-dot(d,d),0.04)), d.y);
            entryHeight = cameraPosition.y + surface.a;
            float confidence = smoothstep(1.5, 5.0, min(firstMargin, min(margin.x,margin.y)))
                * (1.0 - smoothstep(0.12, 0.50, abs(entryHeight-height)));
            float visibility = surface.b;
            if (confidence < 1.0) {
                vec3 edgeEntry = point - flatRay * (max(height-point.y,0.0) / max(-flatRay.y,0.2));
                visibility = mix(waterSunVisibility(edgeEntry, 0.025), visibility, confidence);
                incoming = normalize(mix(flatRay, incoming, confidence));
                entryHeight = mix(height, entryHeight, confidence);
            }
            return waterSubmergedVisibility(point, entryHeight, visibility);
        }
    }
    entryHeight = height;
    incoming = flatRay;
    vec3 fallback = point - flatRay * (max(height - point.y, 0.0) / max(-flatRay.y, 0.2));
    return waterSubmergedVisibility(point, height, waterSunVisibility(fallback, 0.025));
}

// 对分段内的Beer衰减解析积分，低采样数也不会额外改变散射能量。
vec3 waterScatteringSegment(vec3 extinction, float opticalStart, float opticalEnd, float segmentLength) {
    vec3 start = exp(-extinction * opticalStart);
    vec3 end = exp(-extinction * opticalEnd);
    vec3 change = extinction * (opticalEnd - opticalStart);
    vec3 integral;
    for (int channel = 0; channel < 3; channel++) {
        float delta = change[channel];
        integral[channel] = abs(delta) < 0.001
            ? start[channel] * (1.0 - delta * 0.5 + delta * delta / 6.0)
            : (start[channel] - end[channel]) / delta;
    }
    return integral * segmentLength;
}

// 固定步数积分真实阴影和光程。透视使平行的日照阴影在画面中朝太阳聚拢，
// 随视角自然展开；不使用固定的世界噪声条带或屏幕放射纹理。
vec3 integrateWaterShafts(vec2 uv, float pathLength, float eyeDepth, float surfaceSky) {
    float skyLevel = clamp(surfaceSky, 0.0, 1.0);
    vec3 sunlight = getSunLightColor();
    if (UNDERWATER_SHAFT_STRENGTH <= 0.0 || skyLevel <= 0.03 || luma(sunlight) <= 0.001) {
        return vec3(0.0);
    }
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * screenToView(uv, 0.5));
    vec3 direction = waterSunDirection();
    float stepLength = min(pathLength, 48.0) / float(WATER_SHAFT_STEPS);
    // 无时间降噪时采用固定中点，避免随机积分位置形成显眼的像素颗粒。
    const float jitter = 0.5;
    float waterHeight = cameraPosition.y + eyeDepth;
    vec3 extinction = riverExtinction();
    vec3 sum = vec3(0.0);
    for (int index = 0; index < WATER_SHAFT_STEPS; index++) {
        float distance = (float(index) + jitter) * stepLength;
        vec3 position = cameraPosition + ray * distance;
        vec3 incoming;
        float entryHeight;
        float visibility = waterSegmentSun(position, waterHeight, direction, incoming, entryHeight);
        float depthBelowEntry = entryHeight - cameraPosition.y;
        // 入射光和射向相机的光程一起衰减，使光柱自然融入同一水色。
        float start = float(index) * stepLength;
        float end = start + stepLength;
        float sunPathStart = max(depthBelowEntry - ray.y * start, 0.0)
            / max(-incoming.y, 0.2) * UNDERWATER_DEPTH_DIMMING;
        float sunPathEnd = max(depthBelowEntry - ray.y * end, 0.0)
            / max(-incoming.y, 0.2) * UNDERWATER_DEPTH_DIMMING;
        sum += waterScatteringSegment(extinction, start + sunPathStart, end + sunPathEnd,
            stepLength) * visibility * waterScatteringPhase(dot(ray, -incoming));
    }
    // Use the same scattering cross-section as the river volume. The sun
    // phase and the RGB Beer path already determine beam colour and energy.
    return sum * sunlight * riverScatteringCoefficient() * UNDERWATER_SHAFT_STRENGTH
         * smoothstep(0.03, 0.5, skyLevel) * (1.0 - rainStrength * 0.8);
}

#endif
