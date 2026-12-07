// Independent BSL v7.0p1 wave model. The noise texture reproduces Iris's
// default red channel, separate from Luculent's cloud and lunar atlas.
#ifndef LUCULENT_BSL_WATER_SURFACE
#define LUCULENT_BSL_WATER_SURFACE
uniform sampler2D rtBslWaterNoise;

// Each layer shares the same periodic noise. The paired bands move in
// opposite directions and the slower set takes over at the reference range.
float bslSurfaceHeight(vec2 position, float height, float time, float distant, float fade) {
    const vec3 bands[5] = vec3[5](vec3(1.1, 0.22, 1.0), vec3(1.5, 0.30, 0.8),
                                 vec3(2.5, 0.50, -0.6), vec3(5.0, 1.0, 0.4),
                                 vec3(8.0, 2.0, -0.2));
    float nearHeight = 0.0;
    float farHeight = 0.0;
    for (int band = 0; band < 5; ++band) {
        vec3 bandInfo = bands[band];
        float direction = (band & 1) == 0 ? 1.0 : -1.0;
        float heightDirection = band == 2 || band == 4 ? 1.0 : -1.0;
        if (distant < 1.0) {
            vec2 moving = vec2(direction * time * 0.5 + heightDirection * height * 0.2);
            nearHeight += bandInfo.z * textureLod(rtBslWaterNoise,
                (position + moving) * (bandInfo.x / 1024.0), 0.0).r;
        }
        if (distant > 0.0) {
            vec2 moving = vec2(direction * time + heightDirection * height * 0.1);
            farHeight += bandInfo.z * textureLod(rtBslWaterNoise,
                (position + moving) * (bandInfo.y / 1024.0), 0.0).r;
        }
    }
    return mix(nearHeight, farHeight * 4.0, distant) * fade;
}

// Match the horizontal native face's tangent directions. The parallax shifts
// only the noise lookup; the rasterized water interface stays on its block.
vec3 bslAirWaterNormal(vec3 face, vec3 relative, vec3 view, float distanceToEye) {
#if ENABLE_WATER_WAVES == 0
    return face;
#else
    vec3 world = relative + vec3(mod(cameraPosition.x, 102400.0), cameraPosition.y,
                                mod(cameraPosition.z, 102400.0));
    float distance = sqrt(distanceToEye * distanceToEye + 1.0);
    float facing = clamp(4.0 * dot(face, view), 0.0, 1.0);
    float fade = facing * pow(max(distance, 4.0), -0.25);
    float distant = clamp(distance / 64.0 - 0.125, 0.0, 1.0);
    vec3 tangent = normalize(vec3(1.0, 0.0, 0.0) - face * face.x);
    vec3 bitangent = cross(tangent, face);
    vec2 parallax = -vec2(dot(view, tangent), dot(view, bitangent)) * (distanceToEye / distance);
    vec2 point = world.xz;
    for (int step = 0; step < 4; ++step) {
        float height = bslSurfaceHeight(point, world.y, frameTimeCounter, distant, fade);
        point += parallax * ((height - 0.5) * 0.2);
    }
    float spacing = 0.1 * (1.0 + 0.015 * distance);
    vec2 x = vec2(spacing, 0.0);
    vec2 z = x.yx;
    float left = bslSurfaceHeight(point - x, world.y, frameTimeCounter, distant, fade);
    float right = bslSurfaceHeight(point + x, world.y, frameTimeCounter, distant, fade);
    float back = bslSurfaceHeight(point - z, world.y, frameTimeCounter, distant, fade);
    float front = bslSurfaceHeight(point + z, world.y, frameTimeCounter, distant, fade);
    vec2 slope = vec2(right - left, front - back) / spacing;
    float amplitude = 0.03 * WATER_WAVE_STRENGTH / 2.0;
    vec3 tangentNormal = tangent * slope.x + bitangent * slope.y;
    return normalize(face * (1.0 - amplitude * dot(slope, slope)) + tangentNormal * amplitude);
#endif
}
#endif
