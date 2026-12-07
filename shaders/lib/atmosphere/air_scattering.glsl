// Air scattering.
#ifndef LIB_AIR_SCATTERING_GLSL
#define LIB_AIR_SCATTERING_GLSL

/* 日光体积阴影缓存。固定高度层积分云消光，世界坐标网格随相机平移时按格移动。
 * 缓存位于天空 LUT 右侧的 alpha 区域，沿光线投影后可查询任意近地面体积点。
 */
#include "/lib/lighting/air_shadow_water.glsl"
#include "/lib/lighting/shadow_transmission_inputs.glsl"

// The loader supplies one directional shadow. A lunar volume can use it
// only while the shadow projection actually follows the native moon.
bool airMoonShadowActive() {
    return dot(safeNormalize(moonPosition, vec3(0.0)), getLightDirView()) >= 0.95
        && any(greaterThan(getMoonLightColor(), vec3(0.0)));
}

bool airScatteringEnabled() {
#if ENABLE_SHADOWS == 0 || SIMPLE_DIMENSION != 0
    return false;
#else
    return isEyeInWater == 0 && AIR_SCATTER_STRENGTH > 0.0
        && SKY_HAZE > 0.0 && FOG_DENSITY > 0.0
        && weatherRainAmount() < 0.85 && (getSunHeight() > 0.0 || airMoonShadowActive());
#endif
}

// 相机朝向太阳时以气溶胶前向散射为主，较弱的分子项覆盖侧向观察。
float airScatteringPhase(float cosine) {
    const float g = 0.65;
    float mie = (1.0 - g * g)
              / (4.0 * PI * pow(1.0 + g * g - 2.0 * g * cosine, 1.5));
    float rayleigh = 3.0 * (1.0 + cosine * cosine) / (16.0 * PI);
    return mie * 0.85 + rayleigh * 0.15;
}

// Four first depths in one gather preserve the old bilinear footprint.
// Read caster colour only for texels whose depth actually precedes the sample.
vec3 airDirectionalTransfer(vec2 uv, float receiver) {
    vec2 size = vec2(textureSize(shadowtex0, 0));
    uv = clamp(uv, 0.5 / size, 1.0 - 0.5 / size);
    vec4 depths = textureGather(shadowtex0, uv).wxzy;
    if (all(greaterThanEqual(depths, vec4(receiver)))) {
        return vec3(1.0);
    }
    vec2 pixel = uv * size - 0.5;
    vec2 base = floor(pixel);
    vec2 fraction = fract(pixel);
    vec3 transfer = vec3(0.0);
    for (int index = 0; index < 4; ++index) {
        ivec2 offset = ivec2(index >> 1, index & 1);
        vec2 tap = min(base + vec2(offset) + 0.5, size - 0.5) / size;
        vec2 weight = mix(1.0 - fraction, fraction, bvec2(offset));
        transfer += weight.x * weight.y * shadowSampleTransfer(tap, receiver, depths[index]);
    }
    return transfer;
}

// 附近地表雾沿用原有的灰度遮挡，只计算不透明物体。
float airSunVisibility(vec3 ray, float start, float end) {
    float visibility = 0.0;
    for (int index = 0; index < 2; index++) {
        float distance = mix(start, end, (float(index) + 0.5) * 0.5);
        vec4 projected = shadowProjection * shadowModelView * vec4(ray * distance, 1.0);
        vec3 coordinate = distortShadow(projected.xyz / max(projected.w, EPSILON)) * 0.5 + 0.5;
        if (all(greaterThanEqual(coordinate, vec3(0.0)))
            && all(lessThanEqual(coordinate, vec3(1.0)))) {
            visibility += filteredShadowVisibility(shadowtex1, coordinate.xy, coordinate.z - 0.00015);
        }
    }
    return visibility * 0.5;
}

// 两个沿程采样约束细窄阴影，复用原生投影体的光谱透射。
vec3 airSunTransmission(vec3 origin, vec3 ray, float start, float end) {
    vec3 visibility = vec3(0.0);
    for (int index = 0; index < 2; index++) {
        float distance = mix(start, end, (float(index) + 0.5) * 0.5);
        vec4 projected = shadowProjection * shadowModelView * vec4(origin + ray * distance, 1.0);
        vec3 coordinate = distortShadow(projected.xyz / max(projected.w, EPSILON)) * 0.5 + 0.5;
        if (all(greaterThanEqual(coordinate, vec3(0.0)))
            && all(lessThanEqual(coordinate, vec3(1.0)))) {
            visibility += airDirectionalTransfer(coordinate.xy, coordinate.z - 0.00015);
        }
    }
    return visibility * 0.5;
}

// 平稳的高度介质：云和几何决定光束运动，空气本身不叠加漂移的噪声条带。
float airParticleDensity(vec3 worldPosition) {
    return exp(-max(worldPosition.y - 64.0, 0.0) / 120.0);
}

// 固定距离区间（默认三十二个），遇到几何只截短最后一段，避免重排所有样本造成跳动。
// RGB 是沿途真实受光介质的预乘入散射，alpha 是同一介质的光学不透明度。
vec4 integrateAirScattering(vec2 uv, float sceneDistance, float densityModulation) {
    if (!airScatteringEnabled()) {
        return vec4(0.0);
    }
    vec3 sun = getSunDirWorld();
    bool lunar = sun.y <= 0.0;
    if (!lunar && dot(normalize(sunPosition), getLightDirView()) < 0.95) {
        return vec4(0.0);
    }
    vec3 direction = lunar ? skyMoonDirection() : sun;
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * screenToView(uv, 0.5));
    float range = min(64.0, shadowDistance * 0.8);
    float limit = min(sceneDistance, range);
    float lowLight = 1.0 - smoothstep(0.10, 0.65, direction.y);
    float coefficient = mix(0.0012, 0.0090, lowLight) * SKY_HAZE * FOG_DENSITY
                      * AIR_SCATTER_STRENGTH * smoothstep(0.0, 0.08, direction.y);
    // 区域浑浊度只作极低频的静态调节，光束内部不再叠加流动噪声。
    coefficient *= densityModulation;
    coefficient = min(coefficient, 0.012);
    // 表面使用 albedo * 日光 * NdotL，已隐含 Lambert 的 1/PI。
    // 相函数以每球面度归一化，介质计算须先恢复入射照度。
    // 方向光的体积贡献单独校准，显出遮挡光束而不继续提高全局消光。
    // Calibrate the moon in the volume only, so a dark scene can still show
    // its beam while surface lighting and the solar integral keep their scale.
    vec3 light = (lunar ? getMoonLightColor() * 4.0 : getSunLightColor()) * PI * 1.5
                  * (1.0 - smoothstep(0.15, 0.85, weatherRainAmount()));
    float cloudStart = 0.0;
    float cloudEnd = 0.0;
    // The existing cloud-shadow atlas is solar. Lunar shafts use the native
    // geometry shadow without reprojecting that atlas along the wrong light.
    float cloudNear = lunar ? 1.0 : sampleAirCloudShadow(colortex3, cameraPosition, sun);
    float cloudFar = cloudNear;
    float phase = airScatteringPhase(dot(ray, direction));
    vec3 radiance = vec3(0.0);
    float transmission = 1.0;
    float previous = 0.0;
    for (int index = 0; index < AIR_SCATTER_STEPS; index++) {
        float u = float(index + 1) / float(AIR_SCATTER_STEPS);
        float next = min(u * u * range, limit);
        if (next <= previous) {
            break;
        }
        if (index - (index / 4) * 4 == 0) {
            cloudStart = cloudEnd;
            float group = float(index + 4) / float(AIR_SCATTER_STEPS);
            cloudEnd = group * group * range;
            cloudNear = cloudFar;
            cloudFar = lunar ? 1.0 : sampleAirCloudShadow(colortex3, cameraPosition + ray * cloudEnd, sun);
        }
        float distance = (previous + next) * 0.5;
        vec3 relative = ray * distance;
        float density = airParticleDensity(cameraPosition + relative);
        density *= 1.0 - smoothstep(range * 0.75, range, distance);
        // 远景已有加载距离雾，在其接管前渐退近地面介质。
        density *= 1.0 - smoothstep(far * 0.40, far * 0.65, distance);
        float segment = exp(-coefficient * density * (next - previous));
        vec3 visibility = airSunTransmission(vec3(0.0), ray, previous, next);
        float cloudPosition = clamp((distance - cloudStart) / max(cloudEnd - cloudStart, EPSILON), 0.0, 1.0);
        float cloudVisibility = mix(cloudNear, cloudFar, cloudPosition);
        radiance += transmission * light * phase * visibility * cloudVisibility
                  * 0.90 * (1.0 - segment);
        transmission *= segment;
        previous = next;
    }
    return vec4(radiance, 1.0 - transmission);
}

#endif
