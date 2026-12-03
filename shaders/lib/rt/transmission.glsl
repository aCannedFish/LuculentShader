#include "/lib/rt/radiance.glsl"

// 积分折射首交点在原生 HDR 图像上的双线性足迹。用世界三角形的平面
// 验证每个纹素；相邻共面方块自然过渡，岸壁、天空和前景不向水底漏色。
vec4 rtVisibleBedRadiance(vec3 point, vec3 normal) {
    vec3 receiver = worldToView(point - fract(cameraPosition));
    if (receiver.z >= -near) return vec4(0.0);
    vec2 size = vec2(textureSize(depthtex2, 0));
    vec2 projected = waterProjectPixel(receiver, size);
    vec2 border = min(projected, size - projected);
    float coverage = smoothstep(0.0, 2.0, min(border.x, border.y));
    if (coverage <= 0.0) return vec4(0.0);

    vec3 viewNormal = mat3(gbufferModelView) * normal;
    vec2 texel = projected - 0.5;
    ivec2 base = ivec2(floor(texel));
    vec2 fraction = fract(texel);
    float tolerance = max(0.002, -receiver.z * 0.0002);
    vec4 sum = vec4(0.0);
    for (int i = 0; i < 4; ++i) {
        ivec2 corner = ivec2(i & 1, i >> 1);
        ivec2 tap = base + corner;
        if (any(lessThan(tap, ivec2(0))) || any(greaterThanEqual(tap, ivec2(size)))) continue;
        float depth = texelFetch(depthtex2, tap, 0).r;
        if (depth >= 0.999999) continue;
        vec4 colour = texelFetch(colortex6, tap, 0);
        float tag = fract(colour.a);
        if (tag < 0.0625 || tag >= 0.4375 || dot(waterAxisNormal(tag), normal) < 0.99) continue;
        vec3 observed = screenToView((vec2(tap) + 0.5) / size, depth);
        float gap = abs(dot(observed - receiver, viewNormal));
        float planeWeight = 1.0 - smoothstep(tolerance, tolerance * 2.0, gap);
        vec2 weight = mix(1.0 - fraction, fraction, vec2(corner));
        sum += vec4(colour.rgb, 1.0) * (weight.x * weight.y * planeWeight);
    }
    return sum * coverage;
}

// Intersect the ray with a native tagged face. Iterate until the intersection
// projects back into the depth texel that supplied that plane. The starting
// texel only seeds the search and cannot colour a hit in another texel.
WaterRayHit rtProjectedBed(vec2 uv, vec3 origin, vec3 ray, float limit) {
    ivec2 size = textureSize(depthtex2, 0);
    ivec2 pixel = ivec2(uv * vec2(size));
    for (int attempt = 0; attempt < 4; ++attempt) {
        vec2 centre = (vec2(pixel) + 0.5) / vec2(size);
        float depth = texelFetch(depthtex2, pixel, 0).r;
        float tag = texelFetch(colortex6, pixel, 0).a;
        if (depth >= 0.999999 || tag >= 2.5 || fract(tag) < 0.0625 || fract(tag) >= 0.4375) break;
        vec3 normal = mat3(gbufferModelView) * waterAxisNormal(tag);
        float cosine = dot(normal, ray);
        if (cosine >= -0.0001) break;
        float t = dot(screenToView(centre, depth) - origin, normal) / cosine;
        vec3 hit = origin + ray * t;
        if (t <= 0.0 || t > limit || hit.z >= -near) break;
        vec2 projected = waterProjectPixel(hit, vec2(size));
        if (any(lessThan(projected, vec2(0.0))) || any(greaterThanEqual(projected, vec2(size)))) break;
        ivec2 target = ivec2(projected);
        if (all(equal(target, pixel))) return WaterRayHit(centre, t, false);
        pixel = target;
    }
    return WaterRayHit(uv, -1.0, false);
}

// The verified plane bounds the search for nearer foreground geometry. A
// nearly axial ray can stay in one screen pixel for its entire visible path.
WaterRayHit rtScreenBed(vec2 uv, vec3 position, vec3 ray, float limit) {
    vec3 offset = cross(normalize(position), ray);
    if (dot(offset, offset) > 1e-12) {
        WaterRayHit plane = rtProjectedBed(uv, position, ray, limit);
        float end = plane.distance > 0.0 ? min(plane.distance + 0.02, limit) : limit;
        WaterRayHit trace = traceWaterGeometry(uv, position, ray, end, depthtex2);
        if (trace.distance > 0.0 && (plane.distance <= 0.0 || trace.distance < plane.distance)
            && waterCameraHitSupported(trace, position, ray, depthtex2, false)) return trace;
        return plane;
    }
    ivec2 pixel = ivec2(uv * vec2(textureSize(depthtex2, 0)));
    float depth = texelFetch(depthtex2, pixel, 0).r;
    if (depth < 0.999999) {
        float distance = dot(screenToView(uv, depth) - position, ray);
        if (distance > 0.0 && distance <= limit) return WaterRayHit(uv, distance, false);
    }
    return WaterRayHit(uv, -1.0, false);
}

// Integrate each water interval before applying the next glass filter. Only
// the measured receiver distance determines Beer-Lambert attenuation.
vec3 rtWaterBed(vec2 uv, vec3 position, vec3 normal, vec3 scatter) {
    vec3 viewRay = waterDielectricRay(normalize(position), normal, 1.0 / WATER_IOR).direction;
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * viewRay);
    vec3 start = (gbufferModelViewInverse * vec4(position, 1.0)).xyz + fract(cameraPosition);
    // The scattering opacity is defined over one block. A vanishing water
    // path at the bank transmits the actual material colour continuously.
    vec3 extinction = waterExtinctionCoefficient() - log(max(1.0 - WATER_SURFACE_OPACITY, 0.001));
    float travelled = 0.0;
    vec3 transfer = vec3(1.0);
    vec3 radiance = vec3(0.0);
    for (int layer = 0; layer < 4; ++layer) {
        RtHit hit;
        float begin = travelled + 0.004;
        if (begin >= 48.0 || rtFirstHit(start + ray * begin, ray, 48.0 - begin, hit) != RT_HIT) break;
        vec3 attenuation = exp(-extinction * (0.004 + hit.distance));
        radiance += transfer * (1.0 - attenuation) * scatter;
        transfer *= attenuation;
        travelled = begin + hit.distance;
        vec3 point = start + ray * travelled;
        if (hit.glass) {
            transfer *= mix(vec3(1.0), sqrt(hit.albedo), 0.65);
            continue;
        }
        vec4 visible = rtVisibleBedRadiance(point, hit.normal);
        vec3 bed = visible.rgb;
        if (visible.a < 0.9999) {
            float pixelAngle = 2.0 * abs(gbufferProjectionInverse[1][1]) / max(viewHeight, 1.0);
            float footprint = (length(position) + travelled) * pixelAngle * float(RT_OPTICS_STRIDE);
            rtFilterMirrorTexel(hit, ray, footprint);
            bed += (1.0 - visible.a) * rtWaterMirrorOutgoing(hit, point, shadowtex0);
        }
        return radiance + transfer * bed;
    }

    WaterRayHit bed = rtScreenBed(uv, position, viewRay, far);
    if (bed.distance > travelled && waterCameraHitSupported(bed, position, viewRay, depthtex2, false)) {
        ivec2 pixel = ivec2(waterBedUv(bed.uv) * vec2(textureSize(colortex6, 0)));
        vec3 colour = texelFetch(colortex6, pixel, 0).rgb;
        vec3 attenuation = exp(-extinction * (bed.distance - travelled));
        return radiance + transfer * mix(scatter, colour, attenuation);
    }
    // Without a receiver the remaining water column tends to its scatter colour.
    return radiance + transfer * scatter;
}
