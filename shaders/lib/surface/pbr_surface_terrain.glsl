// Pbr surface for forward.
#ifndef LIB_PBR_SURFACE_GLSL
#define LIB_PBR_SURFACE_GLSL
/* LabPBR 1.3通用通道解码。不识别方块名称、矿石颜色或特定资源包。
 * specular与normal是线性数据贴图；albedo由调用者预先转为线性颜色。
 */
#include "/lib/surface/labpbr_forward.glsl"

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
    // 高度查询的足迹始终来自原始 UV。斜视或距离截止时平滑减弱位移。
    float strength = smoothstep(0.08, 0.16, viewTangent.z)
        * (1.0 - smoothstep(POM_DISTANCE * 0.85, float(POM_DISTANCE), length(position)));
    vec2 halfTexel = 0.5 / vec2(textureSize(normals, 0));
    vec2 inset = min(max(halfTexel, 0.5 * max(abs(du), abs(dv))), tile.zw * 0.5);
    vec2 minimum = tile.xy - tile.zw + inset;
    vec2 maximum = tile.xy + tile.zw - inset;
    float initialDepth = 1.0 - textureGrad(normals, clamp(uv, minimum, maximum), du, dv).a;
    if (initialDepth < 0.5 / 255.0) return uv;
#if POM_QUALITY == 1
    const int steps = 8;
#elif POM_QUALITY == 2
    const int steps = 16;
#else
    const int steps = 24;
#endif
    vec2 direction = viewTangent.xy / viewTangent.z * tile.zw * (0.5 * strength);
    float layer = 0.0;
    float previousLayer = 0.0;
    float previousDifference = -initialDepth;
    float difference = previousDifference;
    for (int index = 1; index <= steps; index++) {
        previousLayer = layer;
        previousDifference = difference;
        layer = float(index) / float(steps);
        vec2 candidate = clamp(uv - direction * layer, minimum, maximum);
        difference = layer - (1.0 - textureGrad(normals, candidate, du, dv).a);
        if (difference >= 0.0) break;
    }
    float weight = clamp(difference / max(difference - previousDifference, 0.00001), 0.0, 1.0);
    vec2 shift = direction * mix(layer, previousLayer, weight);
    // 相邻面可能使用不同图块。边界两侧都回到各自的原生 UV；衰减宽度仅取
    // 本像素实际位移的两倍，避免在贴图边缘形成整条挤在最后一个纹素上的条带。
    vec2 margin = max(min(uv - minimum, maximum - uv), vec2(0.0));
    vec2 clearance = mix(vec2(2.0), margin / max(abs(shift), vec2(1e-12)),
                         greaterThan(abs(shift), vec2(1e-12)));
    float fade = smoothstep(0.0, 2.0, min(clearance.x, clearance.y));
    return uv - shift * fade;
#endif
}

// 各 LabPBR 通道与颜色贴图共享原生几何的导数，POM 的分段位移不改变 mip 层。
LabPbrMaterial readPbrSurface(vec3 albedo, vec2 uv, vec2 atlasDx, vec2 atlasDy) {
    vec4 normalMap = textureGrad(normals, uv, atlasDx, atlasDy);
    if (dot(abs(normalMap), vec4(1.0)) < 0.00001) {
        normalMap = vec4(0.5, 0.5, 1.0, 1.0);
    }
    return decodeLabPbr(albedo, textureGrad(specular, uv, atlasDx, atlasDy), normalMap);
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
vec3 pbrLocalGloss(SurfaceMaterial m, vec3 normalView, vec3 tangentView, vec3 position,
                   float anisotropy, bool reflective) {
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
    vec3 normal = normalize(mat3(gbufferModelViewInverse) * normalView);
    vec3 tangent = normalize(mat3(gbufferModelViewInverse) * tangentView);
    vec3 view = normalize(mat3(gbufferModelViewInverse) * -position);
#if ENABLE_COLOURED_LIGHTING == 1 && defined(WL_TERRAIN_RECEIVER)
    vec3 nearDiffuse;
    vec3 glossy = wlGlossFromSamples(m, normal, tangent, view, viewToAbsoluteWorld(position), anisotropy,
        wlTerrainReceivers, wlTerrainWeights, true, reflective, nearDiffuse);
    wlTerrainIrradiance = max(wlTerrainIrradiance + nearDiffuse, vec3(0.0));
    return glossy;
#else
    return reflective ? wlGloss(m, normal, tangent, view, viewToAbsoluteWorld(position), anisotropy) : vec3(0.0);
#endif
#else
    return vec3(0.0);
#endif
}

vec3 pbrDirectGloss(SurfaceMaterial m, vec3 normal, vec3 position, vec2 uv,
                    vec2 lightmap, vec3 shadow, bool reflective) {
    vec3 tangent = pbrGlossTangent(normal, position, uv);
    vec3 view = safeNormalize(-position, normal);
    float anisotropy = MATERIAL_ANISOTROPY * (1.0 - m.roughness);
    vec3 solar = vec3(0.0);
    vec3 daylight = shadow * smoothstep(0.60, 0.96, lightmapLevel(lightmap.y));
    if (reflective && any(greaterThan(daylight, vec3(0.0)))) {
        vec3 sun = getSunLightColor();
        vec3 moon = getMoonLightColor();
        if (any(greaterThan(sun, vec3(0.0))))
            solar += materialAnisotropicSpecular(m, normal, tangent, view, normalize(sunPosition), sun, anisotropy);
        if (any(greaterThan(moon, vec3(0.0))))
            solar += materialAnisotropicSpecular(m, normal, tangent, view, normalize(moonPosition), moon, anisotropy);
        if (any(greaterThan(solar, vec3(0.0))))
            solar *= daylight * cloudProjectedShadow(viewToAbsoluteWorld(position),
                normalize(mat3(gbufferModelViewInverse) * getLightDirView()));
    }
    float glossGain = materialDirectGlossGain(m, dot(normal, view));
    solar *= glossGain;
#ifdef WL_RECORD_TERRAIN_LIGHT
    if (wlDeferTerrain) {
        wlDeferredTangent = normalize(mat3(gbufferModelViewInverse) * tangent);
        return solar;
    }
#endif
    return solar + pbrLocalGloss(m, normal, tangent, position, anisotropy, reflective) * glossGain;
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
    SurfaceMaterial directMaterial = m;
    directMaterial.roughness = materialDirectRoughness(sqrt(max(pbr.roughness, 0.0)));
    vec3 direct = pbrDirectGloss(directMaterial, normal, position, uv, lightmap, shadow, reflective) * strength;
    vec3 effectiveDiffuse = pbr.albedo * fraction;
#ifdef WL_RECORD_TERRAIN_LIGHT
    wlDeferredDiffuse = effectiveDiffuse;
#endif
    vec3 diffuse = computeSurfaceLighting(effectiveDiffuse, normal, lightmap, shadow,
        occlusion * pbr.ao, position, surfaceDirectLightGain);
#ifdef RT_DEFER_TERRAIN_GI
    // Neither the navigation floor, self-emission nor specular light
    // should be bounced again. This layer precedes camera fog and hands.
    rtBounceDiffuse = max(diffuse - effectiveDiffuse * wlDeferredFloor, vec3(0.0));
#endif
    vec3 environment = vec3(0.0);
    if (reflective) {
        vec3 direction = normalize(mat3(gbufferModelViewInverse) * normal);
        environment = materialAmbientEnvironment(direction, lightmap, position)
            * materialSurfaceWeight(m, sqrt(max(pbr.roughness, 0.0)), dot(normal, view)) * strength;
    }
#ifdef LUCULENT_CAPTURE_INDIRECT
    surfaceIndirectRadiance += environment;
#endif
    vec3 emission = pbr.albedo * pbr.emission * ORE_GLOW_STRENGTH * 4.0;
    reflectionSource = diffuse + environment + emission;
    return reflectionSource + direct;
}
#endif
