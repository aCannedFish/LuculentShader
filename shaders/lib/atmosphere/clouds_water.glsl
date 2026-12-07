// Clouds for water.
#ifndef LIB_CLOUDS_GLSL
#define LIB_CLOUDS_GLSL

/*
 * Continuous cloud density and inexpensive projected cloud shadows.
 * The tiled 64-cubed periodic field is baked by tools/build_sky_assets.py.
 * Weather changes cloud coverage and vertical profile; three Worley bands erode
 * the boundary without introducing a block lattice or per-frame shape popping.
 * A finite, camera-centred weather field fades into the horizon before its
 * boundary. View rays, environment lookups and projected shadows share it.
 */
#include "/lib/atmosphere/cloud_density_water.glsl"

/* 表面光照。分别计算日月直射、天空环境光与局部方块光；AO 作用于间接项。
 * 配套数据就绪时接入独立点光阴影和体素 GI，其他情况使用原版光照场。
 */
#include "/lib/lighting/lighting_water.glsl"

/* Sky lookup, circular celestial bodies and a continuous stellar background. */
#include "/lib/atmosphere/sky_water.glsl"

#include "/lib/atmosphere/cloud_illumination.glsl"

vec3 getCloudRayWorld(vec2 uv) {
    return skyViewDirection(uv);
}

float cloudPhase(float cosine, float g) {
    return (1.0 - g * g) / (4.0 * PI * pow(max(1.0 + g * g - 2.0 * g * cosine, 0.01), 1.5));
}

// Increasing light steps probe both the local shell and the surrounding mass.
float cloudLightOpticalDepth(vec3 position, vec3 direction, int samples) {
    float sum = 0.0;
    float previous = 0.0;
    for (int index = 0; index < 5; index++) {
        if (index >= samples) {
            break;
        }
        float u = float(index + 1) / float(samples);
        float next = CLOUD_THICKNESS * 1.4 * u * u;
        float interval = next - previous;
        sum += cloudDensity(position + direction * (previous + next) * 0.5, false) * interval;
        previous = next;
    }
    return sum * 0.04 * CLOUD_OPACITY;
}

// atmosphere 由调用方提供：deferred 构建环境 LUT 时天空 LUT 尚不可读。
vec4 traceVolumetricCloudsLit(vec3 origin, vec3 ray, float limit, bool reflection, vec3 atmosphere) {
    if (CLOUD_OPACITY <= 0.0 || CLOUD_COVERAGE <= 0.0) {
        return vec4(0.0);
    }
    float entry;
    float exit;
    if (!cloudRayInterval(origin, ray, limit, entry, exit)) {
        return vec4(0.0);
    }
    int samples = CLOUD_QUALITY == 0 ? 24 : (CLOUD_QUALITY == 1 ? 40 : 64);
    int lightSamples = CLOUD_QUALITY == 0 ? 2 : (CLOUD_QUALITY == 1 ? 3 : 5);
    if (reflection) {
        samples = 16;
        lightSamples = 2;
    }
    vec3 lightDirection, direct, ambient, horizonLight;
    float solarLimb;
    cloudIncidentLight(ray, lightDirection, direct, ambient, horizonLight, solarLimb);
    float cosine = dot(ray, lightDirection);
    float phase = cloudPhase(cosine, 0.62) * 0.8 + cloudPhase(cosine, -0.20) * 0.2;
    // Neighbouring mirror pixels see the same cloud volume. A shared midpoint
    // keeps the 16-step cloud estimate coherent as the reflected image moves.
#ifdef WATER_REFLECTION_COMPUTE
    float jitter = 0.5;
#else
    float jitter = reflection ? 0.5 : cloudCellHash(floor(gl_FragCoord.xy));
#endif
    vec4 bolt = lightningState();
    float flash = lightningPulse(bolt);
    vec3 accumulated = vec3(0.0);
    float transmission = 1.0;
    float previous = entry;
    for (int index = 0; index < 64; index++) {
        if (index >= samples || transmission < 0.015) {
            break;
        }
        float u = float(index + 1) / float(samples);
        float next = mix(entry, exit, u * u);
        float stepLength = next - previous;
        vec3 position = origin + ray * mix(previous, next, 0.25 + jitter * 0.5);
        float height;
        float density = cloudDensityWithHeight(position, stepLength < 45.0, height);
        previous = next;
        if (density <= 0.0001) {
            continue;
        }
        float opticalDepth = cloudLightOpticalDepth(position, lightDirection, lightSamples);
        float lightTransmission = exp(-opticalDepth);
        // A second, softer term and a powder approximation preserve luminous
        // shells and soften the contrast inside optically thick cloud masses.
        float multiple = exp(-opticalDepth * 0.28) * 0.22;
        float powder = 1.0 - exp(-density * 8.0);
        // Below the solar limb the glow arrives from the broad horizon sky.
        // Its attenuation cannot depend on a ray that now follows the moon.
        float horizonVisibility = mix(1.0 - powder, lightTransmission, solarLimb);
        vec3 source = ambient * mix(0.40, 1.0, height)
                    + horizonLight * mix(0.28, 1.0, height) * (0.35 + 0.65 * horizonVisibility)
                    + direct * (lightTransmission * phase * 5.0 + multiple) * mix(0.65, 1.0, powder);
        // The outer cloud field loses contrast before its density vanishes,
        // so the finite horizon blends into the same atmosphere as the sky.
        float aerial = exp(-length(position - origin) * mix(0.00016, 0.00035, rainStrength))
                     * cloudHorizonVisibility(position);
        source = mix(atmosphere, source * CLOUD_BRIGHTNESS, aerial);
        source += lightningCloudIrradiance(position, bolt, flash);
        float segmentTransmission = exp(-density * stepLength * 0.04 * CLOUD_OPACITY);
        accumulated += transmission * (1.0 - segmentTransmission) * source;
        transmission *= segmentTransmission;
    }
    return vec4(accumulated, 1.0 - transmission);
}

vec4 traceVolumetricCloudsFrom(vec3 origin, vec3 ray, float limit, bool reflection) {
    return traceVolumetricCloudsLit(origin, ray, limit, reflection, skyAtmosphereRadiance(ray));
}

// 反射与水下视线共用的云环境：deferred 每帧以天空 LUT 的映射构建，
// 存放在 colortex3 的 y∈[size.y, 2size.y)，rgb 为预乘辐射，a 为不透明度。
vec4 cloudEnvironment(vec3 direction) {
    if (direction.y <= CLOUD_MIN_DIRECTION_Y || CLOUD_OPACITY <= 0.0 || CLOUD_COVERAGE <= 0.0) {
        return vec4(0.0);
    }
    vec2 coordinate = skyLookupCoordinate(direction);
    return sampleSkyStrip(coordinate, 1.0);
}

vec4 traceVolumetricClouds(vec3 ray, float limit) {
    if (isEyeInWater == 1) {
        return vec4(0.0);
    }
    return traceVolumetricCloudsFrom(cameraPosition, ray, limit, false);
}

#endif
