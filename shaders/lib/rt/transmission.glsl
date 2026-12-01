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

// 水下光程、消光和接收面使用同一条 Snell 光线。照相机看不到的部分使用
// 该实际交点的材质、天光和局部照明；穿过玻璃时沿原光线累计透射。
vec3 rtWaterBed(vec2 uv, vec3 position, vec3 normal, vec3 scatter) {
    float eta = 1.0 / mix(1.0, WATER_IOR, WATER_REFRACTION_STRENGTH);
    vec3 viewRay = refract(normalize(position), normal, eta);
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * viewRay);
    vec3 start = (gbufferModelViewInverse * vec4(position, 1.0)).xyz + fract(cameraPosition);
    float travelled = 0.004;
    vec3 transfer = vec3(1.0);
    for (int layer = 0; layer < 4; ++layer) {
        RtHit hit;
        if (rtFirstHit(start + ray * travelled, ray, 48.0 - travelled, hit) != RT_HIT) break;
        travelled += hit.distance;
        vec3 point = start + ray * travelled;
        if (hit.glass) {
            transfer *= mix(vec3(1.0), sqrt(hit.albedo), 0.65);
            travelled += 0.004;
            continue;
        }
        vec4 visible = rtVisibleBedRadiance(point, hit.normal);
        vec3 bed = visible.rgb;
        if (visible.a < 0.9999) {
            float pixelAngle = 2.0 * abs(gbufferProjectionInverse[1][1]) / max(viewHeight, 1.0);
            float footprint = (length(position) + travelled) * pixelAngle * float(RT_OPTICS_STRIDE);
            rtFilterMirrorTexel(hit, ray, footprint);
            bed += (1.0 - visible.a) * rtOutgoing(hit, point, rtSunlight(hit, point, shadowtex0));
        }
        vec3 attenuation = exp(-(waterExtinctionCoefficient() + WATER_SURFACE_OPACITY * 3.0) * travelled);
        return mix(scatter, bed * transfer, attenuation);
    }
    // At the finite scene boundary the existing distant solver projects the
    // same Snell direction onto a bed observed in native pre-water depth.
    return distantWaterBed(uv, position, normal, scatter);
}
