#ifndef LUCULENT_SOLID_GLOSS
#define LUCULENT_SOLID_GLOSS

// A polished surface replaces the directionless part of its existing
// environment lobe. Rough diffuse materials keep their broad native BRDF.
float solidGlossAmount(float roughness) {
    return 1.0 - smoothstep(0.12, 0.46, roughness);
}

// The screen footprint of a rough lobe grows with hit distance. Depth-guided
// taps avoid spreading a foreground object across a distant wall.
vec3 solidGlossFootprint(sampler2D scene, sampler2D depths, vec3 receiver,
                         vec3 origin, float roughness, vec3 centre) {
    vec4 clip = gbufferProjection * vec4(receiver, 1.0);
    if (clip.w <= near) return centre;
    vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
    if (any(lessThanEqual(uv, vec2(0.0))) || any(greaterThanEqual(uv, vec2(1.0)))) return centre;
    float expected = -receiver.z;
    float tolerance = max(0.06, expected * 0.012);
    if (abs(linearizeDepth(textureLod(depths, uv, 0.0).r) - expected) > tolerance) return centre;
    float cone = roughness * roughness * length(receiver - origin);
    float pixels = clamp(cone * abs(gbufferProjection[1][1]) * viewHeight
        / max(2.0 * expected, 0.01), 0.0, 12.0);
    if (pixels < 0.5) return centre;
    const vec2 disk[6] = vec2[6](vec2(0.91, 0.18), vec2(-0.91, -0.18),
        vec2(0.24, 0.69), vec2(-0.24, -0.69), vec2(-0.42, 0.37), vec2(0.42, -0.37));
    vec3 sum = centre * 2.0;
    float total = 2.0;
    for (int i = 0; i < 6; ++i) {
        vec2 tap = uv + disk[i] * pixels / vec2(viewWidth, viewHeight);
        if (any(lessThanEqual(tap, vec2(0.0))) || any(greaterThanEqual(tap, vec2(1.0)))) continue;
        float difference = abs(linearizeDepth(textureLod(depths, tap, 0.0).r) - expected);
        float w = 1.0 - smoothstep(tolerance, tolerance * 4.0 + cone, difference);
        sum += textureLod(scene, tap, 0.0).rgb * w;
        total += w;
    }
    return sum / total;
}

// Both terrain pipelines pass unexposed HDR. The forward caller divides the
// correction by its output alpha before ordinary straight-alpha compositing.
vec3 solidGlossCorrection(sampler2D scene, sampler2D depths, vec3 position, vec3 normal,
                          float roughness, vec3 weight, vec3 environment, out float confidence) {
    confidence = 0.0;
    if (max(weight.r, max(weight.g, weight.b)) < 0.0008) return vec3(0.0);
    vec3 origin = position + normal * 0.028;
    vec3 receiver;
    vec4 hit;
#ifdef RT_STREAM_FORWARD
    hit = vec4(0.0);
#if RT_VIEW != 2
    hit = traceBslScreenOnly(scene, depths, origin, normal, receiver);
#endif
#else
    hit = traceGlossyWorld(scene, depths, origin, normal, roughness * roughness, receiver);
#endif
    confidence = clamp(hit.a, 0.0, 1.0);
    if (confidence <= 0.0) return vec3(0.0);
    vec3 filtered = solidGlossFootprint(scene, depths, receiver, origin, roughness, hit.rgb);
    vec3 radiance = mix(environment, filtered, confidence);
    return weight * (radiance - environment);
}
#endif
