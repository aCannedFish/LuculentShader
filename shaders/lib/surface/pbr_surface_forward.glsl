// Pbr surface for forward.
#ifndef LIB_PBR_SURFACE_GLSL
#define LIB_PBR_SURFACE_GLSL
/* LabPBR 1.3通用通道解码。不识别方块名称、矿石颜色或特定资源包。
 * specular与normal是线性数据贴图；albedo由调用者预先转为线性颜色。
 */
#include "/lib/surface/labpbr_forward.glsl"

/* Surface material lighting shares solar transmission and the companion's
 * existing per-light visibility. Local specular is never gated by solar shadow.
 */
#include "/lib/surface/material_lighting.glsl"

uniform sampler2D normals;
uniform sampler2D specular;

// 高度数据的POM只在有效原生图集范围内步进。平坦高度直接退出，演示包没有额外成本。
vec2 pbrParallaxUv(vec2 uv, vec3 position, vec3 geometric, vec4 tile) {
#if POM_QUALITY == 0
    return uv;
#else
    vec3 dx = dFdx(position);
    vec3 dy = dFdy(position);
    vec2 du = dFdx(uv);
    vec2 dv = dFdy(uv);
    float determinant = du.x * dv.y - du.y * dv.x;
    vec3 tangent = dx * dv.y - dy * du.y;
    vec3 bitangent = dy * du.x - dx * dv.x;
    if (length(position) > POM_DISTANCE || min(tile.z, tile.w) <= 0.0
        || abs(determinant) < 1e-12 || dot(tangent, tangent) < 1e-16) return uv;
    tangent = normalize(tangent * sign(determinant));
    bitangent = safeNormalize(bitangent * sign(determinant), cross(geometric, tangent));
    vec3 view = safeNormalize(-position, geometric);
    vec3 viewTangent = vec3(dot(view, tangent), dot(view, bitangent), dot(view, geometric));
    if (viewTangent.z <= 0.08) return uv;
    float initialDepth = 1.0 - texture(normals, uv).a;
    if (initialDepth < 0.5 / 255.0) return uv;
#if POM_QUALITY == 1
    const int steps = 8;
#elif POM_QUALITY == 2
    const int steps = 16;
#else
    const int steps = 24;
#endif
    vec2 pixel = 0.5 / vec2(textureSize(normals, 0));
    vec2 minimum = tile.xy - tile.zw + pixel;
    vec2 maximum = tile.xy + tile.zw - pixel;
    vec2 direction = viewTangent.xy / viewTangent.z * tile.zw * 0.5;
    vec2 current = uv;
    vec2 previous = uv;
    float previousDifference = -initialDepth;
    float difference = previousDifference;
    for (int index = 1; index <= steps; index++) {
        float depth = float(index) / float(steps);
        vec2 candidate = uv - direction * depth;
        if (any(lessThan(candidate, minimum)) || any(greaterThan(candidate, maximum))) return current;
        previous = current;
        previousDifference = difference;
        current = candidate;
        difference = depth - (1.0 - texture(normals, current).a);
        if (difference >= 0.0) break;
    }
    float weight = clamp(difference / max(difference - previousDifference, 0.00001), 0.0, 1.0);
    return mix(current, previous, weight);
#endif
}

LabPbrMaterial readPbrSurface(vec3 albedo, vec2 uv) {
    vec4 normalMap = texture(normals, uv);
    if (dot(abs(normalMap), vec4(1.0)) < 0.00001) {
        normalMap = vec4(0.5, 0.5, 1.0, 1.0);
    }
    return decodeLabPbr(albedo, texture(specular, uv), normalMap);
}

// Bitangent指向纹理V增大方向，与LabPBR DirectX绿色通道约定一致。
vec3 pbrSurfaceNormal(vec3 geometric, vec3 position, vec2 uv, vec3 tangentNormal) {
    vec3 dx = dFdx(position);
    vec3 dy = dFdy(position);
    vec2 du = dFdx(uv);
    vec2 dv = dFdy(uv);
    float determinant = du.x * dv.y - du.y * dv.x;
    vec3 tangent = dx * dv.y - dy * du.y;
    vec3 bitangent = dy * du.x - dx * dv.x;
    if (abs(determinant) < 1e-12 || dot(tangent, tangent) < 1e-16) return geometric;
    tangent = normalize(tangent * sign(determinant));
    bitangent = safeNormalize(bitangent * sign(determinant), cross(geometric, tangent));
    return safeNormalize(mat3(tangent, bitangent, geometric) * tangentNormal, geometric);
}

SurfaceMaterial pbrBrdfMaterial(LabPbrMaterial pbr) {
    SurfaceMaterial m;
    m.f0 = pbr.f0;
    // 现有GGX内部将感知粗糙度平方为分布alpha，避免对LabPBR值重复平方。
    m.roughness = max(sqrt(max(pbr.roughness, 0.0)), MATERIAL_GLOSS_ROUGHNESS);
    m.metallic = pbr.metallic;
    return m;
}

vec3 pbrGlossTangent(vec3 normal, vec3 position, vec2 uv) {
    vec3 tangent = dFdx(position) * dFdy(uv).y - dFdy(position) * dFdx(uv).y;
    vec3 fallback = abs(normal.y) < 0.9 ? cross(normal, vec3(0.0, 1.0, 0.0))
        : cross(normal, vec3(1.0, 0.0, 0.0));
    return safeNormalize(tangent - normal * dot(normal, tangent), normalize(fallback));
}

// 现有原生光源候选与逐灯透射缓存提供局部高光，完全不查询反射场景。
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
#include "/lib/rt/world_gloss.glsl"
#endif
vec3 pbrLocalGloss(SurfaceMaterial m, vec3 normalView, vec3 tangentView, vec3 position, float anisotropy) {
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
    vec3 normal = normalize(mat3(gbufferModelViewInverse) * normalView);
    vec3 tangent = normalize(mat3(gbufferModelViewInverse) * tangentView);
    vec3 view = normalize(mat3(gbufferModelViewInverse) * -position);
    return wlGloss(m, normal, tangent, view, viewToAbsoluteWorld(position), anisotropy);
#else
    return vec3(0.0);
#endif
}

vec3 pbrDirectGloss(SurfaceMaterial m, vec3 normal, vec3 position, vec2 uv,
                    vec2 lightmap, vec3 shadow) {
    vec3 tangent = pbrGlossTangent(normal, position, uv);
    vec3 view = safeNormalize(-position, normal);
    float anisotropy = MATERIAL_ANISOTROPY * (1.0 - m.roughness);
    vec3 solar = materialAnisotropicSpecular(m, normal, tangent, view,
        normalize(sunPosition), getSunLightColor(), anisotropy)
        + materialAnisotropicSpecular(m, normal, tangent, view,
            normalize(moonPosition), getMoonLightColor(), anisotropy);
    float sky = smoothstep(0.60, 0.96, lightmapLevel(lightmap.y));
    solar *= shadow * sky * cloudProjectedShadow(viewToAbsoluteWorld(position),
        normalize(mat3(gbufferModelViewInverse) * getLightDirView()));
    return solar + pbrLocalGloss(m, normal, tangent, position, anisotropy);
}

vec3 computePbrLighting(LabPbrMaterial pbr, vec3 normal, vec2 lightmap, vec3 shadow,
                       float occlusion, vec3 position, vec2 uv, out vec3 reflectionSource) {
    SurfaceMaterial m = pbrBrdfMaterial(pbr);
    float strength = ENABLE_MATERIAL_REFLECTIONS == 1 ? MATERIAL_REFLECTION_STRENGTH : 0.0;
    vec3 view = safeNormalize(-position, normal);
    bool reflective = max(max(m.f0.r, m.f0.g), m.f0.b) > 0.0001 && strength > 0.0;
    vec3 fraction = vec3(1.0);
    if (reflective) {
        // 偏漫反射的Glossy风格为粗糙金属保留少量基底散射。
        fraction = mix(vec3(1.0), (1.0 - 0.85 * m.metallic)
            * (1.0 - materialFresnel(m.f0, dot(normal, view))), strength);
    }
    vec3 diffuse = computeSurfaceLighting(pbr.albedo * fraction, normal, lightmap, shadow,
        occlusion * pbr.ao, position);
    vec3 environment = vec3(0.0);
    vec3 direct = vec3(0.0);
    if (reflective) {
        vec3 direction = normalize(mat3(gbufferModelViewInverse) * normal);
        environment = materialAmbientEnvironment(direction, lightmap, position)
            * materialSurfaceWeight(m, sqrt(max(pbr.roughness, 0.0)), dot(normal, view)) * strength;
        direct = pbrDirectGloss(m, normal, position, uv, lightmap, shadow) * strength;
    }
#ifdef LUCULENT_CAPTURE_INDIRECT
    surfaceIndirectRadiance += environment;
#endif
    vec3 emission = pbr.albedo * pbr.emission * ORE_GLOW_STRENGTH * 4.0;
    reflectionSource = diffuse + environment + emission;
    return reflectionSource + direct;
}
#endif
