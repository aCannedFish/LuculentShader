// Local and celestial illumination of rough, transparent PBR surfaces.
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
#include "/lib/rt/world_gloss.glsl"
#endif
vec3 transparentLocalGloss(SurfaceMaterial m, vec3 normalView, vec3 tangentView, vec3 position, vec3 viewDirection, float anisotropy) {
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
    vec3 normal = normalize(mat3(gbufferModelViewInverse) * normalView);
    vec3 tangent = normalize(mat3(gbufferModelViewInverse) * tangentView);
    vec3 view = normalize(mat3(gbufferModelViewInverse) * viewDirection);
    return wlGloss(m, normal, tangent, view, viewToAbsoluteWorld(position), anisotropy);
#else
    return vec3(0.0);
#endif
}

vec3 transparentDirectGloss(SurfaceMaterial m, vec3 normal, vec3 position, vec3 tangent,
                            vec3 view, vec2 lightmap, vec3 shadow) {
    float anisotropy = MATERIAL_ANISOTROPY * (1.0 - m.roughness);
    vec3 solar = materialAnisotropicSpecular(m, normal, tangent, view,
        normalize(sunPosition), getSunLightColor(), anisotropy)
        + materialAnisotropicSpecular(m, normal, tangent, view,
            normalize(moonPosition), getMoonLightColor(), anisotropy);
    float sky = smoothstep(0.60, 0.96, lightmapLevel(lightmap.y));
    solar *= shadow * sky * cloudProjectedShadow(viewToAbsoluteWorld(position),
        normalize(mat3(gbufferModelViewInverse) * getLightDirView()));
    return solar + transparentLocalGloss(m, normal, tangent, position, view, anisotropy);
}

// Return straight-alpha forward colour. Both callers composite this same
// material response after evaluating the actual sprite and lightmap.
vec4 transparentPbrLayer(LabPbrMaterial pbr, inout vec3 normal, vec3 tangent, vec3 position,
                         vec3 view, vec2 lm, float shadow, float alpha) {
    vec3 colour = computeSurfaceLighting(pbr.albedo, normal, lm, vec3(shadow), pbr.ao, position)
                + pbr.albedo * pbr.emission * ORE_GLOW_STRENGTH * 4.0;
#if ENABLE_MATERIAL_REFLECTIONS == 1
    if (max(max(pbr.f0.r, pbr.f0.g), pbr.f0.b) > 0.0001 && MATERIAL_REFLECTION_STRENGTH > 0.0) {
        normal *= dot(normal, view) >= 0.0 ? 1.0 : -1.0;
        SurfaceMaterial m = pbrBrdfMaterial(pbr);
        vec3 world = normalize(mat3(gbufferModelViewInverse) * normal);
        vec3 fresnel = materialSurfaceWeight(m, sqrt(max(pbr.roughness, 0.0)), dot(normal, view)) * MATERIAL_REFLECTION_STRENGTH;
        vec3 reflection = materialAmbientEnvironment(world, lm, position) * fresnel;
        reflection += transparentDirectGloss(m, normal, position, tangent, view, lm, vec3(shadow))
                    * MATERIAL_REFLECTION_STRENGTH;
        float base = clamp(alpha, 0.0, 1.0);
        alpha = base + (1.0 - base) * max(max(fresnel.r, fresnel.g), fresnel.b);
        colour = (colour * base * (1.0 - fresnel) + reflection) / max(alpha, 0.001);
    }
#endif
    return vec4(applyFog(colour, length(position)), alpha);
}
