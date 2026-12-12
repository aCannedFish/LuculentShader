// Independent adaptation of CaptTatsu's BSL v7.0p1 water-reflection algorithm.
// Preserve its step growth, four refinements and error radius. A bounded 2%
// guard band continues only opaque edge planes, using current-frame texels.
// Callers supply matching world colour/depth and composite their own sky.
#ifndef LUCULENT_BSL_WATER_REFLECTION
#define LUCULENT_BSL_WATER_REFLECTION

vec4 traceBslScreenOnly(sampler2D scene, sampler2D depths, vec3 origin, vec3 normal,
                        bool projectRay, out vec3 receiverPosition) {
    receiverPosition = origin;
    vec3 reflectedDirection = normalize(reflect(normalize(origin), normalize(normal)));
    vec3 stride = reflectedDirection * 1.2;
    vec3 offset = stride;
    int refinements = 0;
    // A wet mirror walks a straight ray. In a perspective projection its
    // homogeneous coordinates are an affine function of ray distance.
    // Keep the original route for projection layouts outside the wet test.
    projectRay = projectRay && gbufferProjection[3].xy == vec2(0.0)
        && gbufferProjection[3].w == 0.0;
    vec4 rayStart = vec4(0.0);
    vec4 rayStep = vec4(0.0);
    float distanceAlongRay = 1.2;
    float distanceStep = distanceAlongRay;
    // An ordinary step keeps distance / step below 2.25 before refinement.
    // Each refinement maps the ratio q to (q - 0.82) / 0.18. Applying these
    // bounds to radius squared gives a 4.21 multiplier on ordinary steps and
    // the smaller multipliers below after refinement. Round all bounds up;
    // keep the original radius test for every possible hit.
    float radiusSquaredUpper = 2.31;
    const vec3 radiusUpperAfterRefinement = vec3(0.0207, 0.0225, 0.0230);
    if (projectRay) {
        rayStart = gbufferProjection * vec4(origin, 1.0);
        rayStep = gbufferProjection * vec4(reflectedDirection, 0.0);
    }
    vec2 texel = 0.5 / vec2(textureSize(depths, 0));

    for (int iteration = 0; iteration < 40; ++iteration) {
        vec3 position = origin + (projectRay ? reflectedDirection * distanceAlongRay : offset);
        vec4 clip = projectRay ? rayStart + rayStep * distanceAlongRay
                               : gbufferProjection * vec4(position, 1.0);
        if (abs(clip.w) < 1e-7) break;
        vec3 projected = clip.xyz / clip.w * 0.5 + 0.5;
        if (projected.z < 0.0 || projected.z > 1.0
            || any(lessThan(projected.xy, vec2(-0.02)))
            || any(greaterThan(projected.xy, vec2(1.02)))) break;
        vec2 sourceUv = clamp(projected.xy, texel, 1.0 - texel);
        bool extended = any(lessThan(projected.xy, vec2(0.0)))
            || any(greaterThan(projected.xy, vec2(1.0)));

        float depth = textureLod(depths, sourceUv, 0.0).r;
        // Clear depth is not a surface. Keep its reconstruction finite, then
        // reject it before refinement rather than treating the far plane as land.
        bool forward = false;
        vec3 receiver = vec3(0.0);
        if (depth < 0.999999) {
            // Reconstruct the receiver with the same jittered depth transform
            // used by the rest of the renderer and the legacy reflection.
            receiver = screenToView(projected.xy, depth);
            forward = dot(receiver - origin, reflectedDirection) > 0.0;
        }
        if (forward && projectRay) {
            vec3 error = position - receiver;
            if (dot(error, error) > radiusSquaredUpper) forward = false;
        }
        float rayStride = projectRay ? distanceStep : length(stride);
        float rayDistance = projectRay ? distanceAlongRay : length(offset);
        float radius = forward ? 1.1 * pow(rayStride * pow(rayDistance, 0.11), 1.1) : 0.0;
        float radiusUpperGrowth = 4.21;
        // A screen occluder can lie behind the reflecting point. The loose
        // search radius must never turn it into a forward reflected receiver.
        if (forward && length(position - receiver) < radius) {
            refinements++;
            if (refinements == 4) {
                vec4 colour = textureLod(scene, sourceUv, 0.0);
#ifdef RT_WATER_COLOUR_MIPS
                // Keep the geometry tag and the intersection at full resolution.
                // Only radiance is filtered to the projected ray footprint.
                float footprint = float(RT_OPTICS_STRIDE) * (length(origin) + length(receiver - origin))
                    / max(-receiver.z, near);
                colour.rgb = textureLod(scene, sourceUv, clamp(log2(max(footprint, 1.0)), 0.0, 4.0)).rgb;
#endif
                // C6 encodes an observed axis-aligned opaque receiver in
                // this interval. Cutouts, sprites and actors may end at the
                // viewport and cannot establish an off-screen continuation.
                if (extended && (colour.a < 1.0625 || colour.a >= 1.4375)) return vec4(0.0);
                float edge = (1.0 / 0.52) * max(abs(projected.x - 0.5), abs(projected.y - 0.5));
                float coverage = clamp(1.0 - pow(edge, 120.0), 0.0, 1.0);
                receiverPosition = receiver;
                // C6 alpha marks world geometry; zero denotes the sky.
                return vec4(colour.rgb, colour.a > 0.5 ? coverage : 0.0);
            }
            if (projectRay) {
                distanceAlongRay -= distanceStep;
                distanceStep *= 0.1;
                radiusUpperGrowth = radiusUpperAfterRefinement[refinements - 1];
            } else {
                offset -= stride;
                stride *= 0.1;
            }
        }
        if (projectRay) {
            distanceStep *= 1.8;
            distanceAlongRay += distanceStep;
            radiusSquaredUpper *= radiusUpperGrowth;
        } else {
            stride *= 1.8;
            offset += stride;
        }
    }
    return vec4(0.0);
}

vec4 traceBslScreenOnly(sampler2D scene, sampler2D depths, vec3 origin, vec3 normal,
                       out vec3 receiverPosition) {
    return traceBslScreenOnly(scene, depths, origin, normal, false, receiverPosition);
}

#ifndef RT_STREAM_FORWARD
#include "/lib/rt/radiance.glsl"
#include "/lib/rt/player_reflection.glsl"

// Resolve any missing screen coverage against the submitted world geometry.
// The caller applies air scattering from the reflected surface to the water.
vec4 traceGlossyWorld(sampler2D scene, sampler2D depths, vec3 origin, vec3 normal,
                     float angularWidth, bool projectRay, out vec3 receiver) {
    vec4 screen = vec4(0.0);
    receiver = origin;
#if RT_VIEW != 2
    screen = traceBslScreenOnly(scene, depths, origin, normal, projectRay, receiver);
#endif
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * reflect(normalize(origin), normalize(normal)));
    vec3 start = (gbufferModelViewInverse * vec4(origin, 1.0)).xyz + fract(cameraPosition) + ray * 0.02;
    float limit = 72.0;
    bool full = screen.a > 0.995;
    if (full && !rtPlayerSegment(start, ray, length(receiver - origin), limit)) return screen;
    RtHit hit;
    int state = rtFirstHit(start, ray, limit, hit);
    if (full && (state != RT_HIT || !rtReflectedPlayer(hit))) return screen;
    if (state == RT_INCOMPLETE) {
        // Capacity loss cannot certify an open sky ray. Retain local measured
        // pre-hand radiance as a low-detail fallback for the missing coverage.
        vec4 clip = gbufferProjection * vec4(origin, 1.0);
        vec2 uv = clamp(clip.xy / clip.w * 0.5 + 0.5, vec2(0.0), vec2(1.0));
        vec3 nearby = textureLod(scene, uv, 0.0).rgb;
        return vec4(mix(nearby, screen.rgb, screen.a), 1.0);
    }
    if (state != RT_HIT) return screen;
    float cone = 2.0 * abs(gbufferProjectionInverse[1][1]) / max(viewHeight, 1.0);
    rtFilterMirrorTexel(hit, ray, (length(origin) + hit.distance) * cone * float(RT_OPTICS_STRIDE) + hit.distance * angularWidth);
    vec3 pos;
    vec3 colour = rtMirrorLighting(start, ray, hit, shadowtex0, pos);
    vec3 worldReceiver = (gbufferModelView * vec4(pos - fract(cameraPosition), 1.0)).xyz;
    if (rtReflectedPlayer(hit)) {
        receiver = worldReceiver;
        return vec4(colour, 1.0);
    }
    receiver = mix(worldReceiver, receiver, screen.a);
    return vec4(mix(colour, screen.rgb, screen.a), 1.0);
}

vec4 traceGlossyWorld(sampler2D scene, sampler2D depths, vec3 origin, vec3 normal,
                     float angularWidth, out vec3 receiver) {
    return traceGlossyWorld(scene, depths, origin, normal, angularWidth, false, receiver);
}

vec4 traceBslWaterReflection(sampler2D scene, sampler2D depths, vec3 origin, vec3 normal, out vec3 receiver) {
    return traceGlossyWorld(scene, depths, origin, normal, 0.0, receiver);
}

// Callers that do not need the reflected air segment retain the original API.
vec4 traceBslWaterReflection(sampler2D scene, sampler2D depths, vec3 origin, vec3 normal) {
    vec3 receiver;
    return traceBslWaterReflection(scene, depths, origin, normal, receiver);
}

#endif

// Match BSL's skylight modulation before blending the SSR confidence.
float bslWaterSkyWeight(float skyLevel) {
    return max(1.25 * skyLevel - 0.25, 0.0);
}

float bslWaterFresnel(float cosine) {
    return 0.01 + 0.99 * pow(1.0 - clamp(cosine, 0.0, 1.0), 5.0);
}

#endif
