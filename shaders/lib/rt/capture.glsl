uniform sampler2D specular;
uniform sampler2D rtPlayerItemAtlas;
#include "/lib/rt/lights.glsl"

// A skin or equipment texture is only bound during its native draw. Preserve
// the colours for optical hits, without reserving a texture slot per entity.
uint rtStorePlayerTexture(vec4 tint) {
    uint slot = atomicAdd(rtPlayerTextureCount, 1u);
    if (slot >= 512u) return 0u;
    // UV axes agree across the two triangles of a skin face. Using a
    // barycentric grid here would shear the pixel art along its diagonal.
    vec2 lower = min(gTexCoord[0], min(gTexCoord[1], gTexCoord[2]));
    vec2 upper = max(gTexCoord[0], max(gTexCoord[1], gTexCoord[2]));
    for (int y = 0; y < 8; ++y) {
        for (int x = 0; x < 8; ++x) {
            vec2 uv = mix(lower, upper, (vec2(x, y) + 0.5) * 0.125);
            vec4 value = tint * textureLod(gtexture, uv, 0.0);
            rtPlayerTexel[64u * slot + uint(x + 8 * y)] = packUnorm4x8(value);
        }
    }
    return slot + 1u;
}

// Retain the active resource pack's LabPBR emission at the triangle centre.
// The existing emission level continues to drive the world-light propagation.
float rtCapturedEmission() {
    if (!isTerrainStage() || gRtEmission[0] <= 0.0) return 0.0;
    vec2 uv = (gTexCoord[0] + gTexCoord[1] + gTexCoord[2]) / 3.0;
    int value = int(round(textureLod(specular, uv, 0.0).a * 255.0));
    return value < 255 ? float(value) / 254.0 : 0.0;
}

// Register actual shadow-draw triangles before rasterization. Water is the ray
// origin interface. Its refraction stays in Luculent's independent water path.
void rtCaptureTriangle() {
    bool fluid = abs(gCaster[0] - 3.0) < 0.1;
    if (!isTerrainStage() && !isActorStage()) return;
    vec3 a = gNativePosition[0];
    vec3 b = gNativePosition[1];
    vec3 c = gNativePosition[2];
    vec3 ab = b - a;
    vec3 ac = c - a;
    vec3 area = cross(ab, ac);
    if (dot(area, area) < 1e-12) return;
    ivec3 first = max(rtBin(min(a, min(b, c)) - 0.0001), ivec3(0));
    ivec3 last = min(rtBin(max(a, max(b, c)) + 0.0001), rtGrid - 1);
    bool nearTriangle = !fluid && all(lessThanEqual(first, last));
    vec3 lo = min(a, min(b, c));
    vec3 hi = max(a, max(b, c));
    bool litTriangle = wlTouchesLight(lo, hi);
    if (!nearTriangle && !litTriangle) return;
    RtTriangle tri;
    tri.a = a;
    tri.ab = ab;
    tri.ac = ac;
    vec2 uvOffset = vec2(0.0);
    vec2 uvScale = vec2(1.0);
    vec2 extent = spriteBounds.zw - spriteBounds.xy;
    if (isTerrainStage() && all(greaterThan(extent, vec2(0.0)))
        && any(notEqual(textureSize(gtexture, 0), atlasSize))) {
        uvOffset = spriteBounds.xy;
        uvScale = extent;
    }
    tri.uvA = packUnorm2x16(uvOffset + uvScale * gTexCoord[0]);
    tri.uvB = packUnorm2x16(uvOffset + uvScale * gTexCoord[1]);
    tri.uvC = packUnorm2x16(uvOffset + uvScale * gTexCoord[2]);
    vec4 tint = (gColor[0] + gColor[1] + gColor[2]) / 3.0;
    // On opaque/cutout terrain separateAo puts vertex occlusion in alpha.
    // Raster coverage and ray visibility both come from the sprite's alpha.
    // Translucent materials and actors keep their actual draw opacity.
    if (isOpaqueTerrainStage()) tint.a = 1.0;
    vec2 levels = (gCasterLight[0] + gCasterLight[1] + gCasterLight[2]) / 3.0;
    bool actor = isActorStage();
    int glassId = int(round(gCaster[0]));
    bool dielectric = !actor && glassBlock(glassId);
    tri.flags = (uint(fluid) << 2u) | uint(actor)
              | (uint(dielectric || abs(gCaster[0] - 2.0) < 0.1) << 1u);
    if (gSimpleLava[0] != 0u) tri.flags |= rtTriangleLavaBit;
    if (actor && gCurrentPlayer[0] != 0) tri.flags |= rtPlayerBit;
    if (dielectric) {
        tri.flags |= uint(glassId) << 8u;
        tint = vec4(glassTransmittance(glassId), 1.0);
    }
    // Non-opaque forward receivers keep the early world-light field.
    if (isTranslucentTerrainStage()) tri.flags |= 16u;
    tri.actorAlpha = actor ? 0u : gEmitterCell[0];
    if (actor) {
        // Entity skins use the draw's own texture. Cache a barycentric alpha
        // footprint while that texture is bound, including during animation.
        vec4 texel = textureLod(gtexture, (gTexCoord[0] + gTexCoord[1] + gTexCoord[2]) / 3.0, 0.0);
        tint.rgb *= texel.rgb;
        for (int y = 0; y < 4; ++y) {
            for (int x = 0; x < 4; ++x) {
                vec2 bary = (vec2(x, y) + 0.5) * 0.25;
                vec2 uv = gTexCoord[0] + bary.x * (gTexCoord[1] - gTexCoord[0])
                    + bary.y * (gTexCoord[2] - gTexCoord[0]);
                if (textureLod(gtexture, uv, 0.0).a > 0.1)
                    tri.actorAlpha |= 1u << uint(x + 4 * y);
            }
        }
    }
    tri.tint = packUnorm4x8(tint);
    tri.lighting = packUnorm4x8(vec4(levels, gRtEmission[0] / 15.0, rtCapturedEmission()));
    if (litTriangle) wlStoreTriangle(tri, lo, hi);
    if (!nearTriangle) return;
    uint id = atomicAdd(rtTriangleCount, 1u);
    if (id >= rtTriangleLimit) {
        atomicOr(rtOverflow, 2u);
        return;
    }
    if ((tri.flags & rtPlayerBit) != 0u) {
        // Unmapped vanilla items and block items use separate live atlases.
        // The shadow pass already knows this draw belongs to the player.
        ivec2 drawSize = textureSize(gtexture, 0);
        bool atlasItem = all(equal(drawSize, textureSize(rtPlayerItemAtlas, 0)))
                      || all(equal(drawSize, textureSize(rtBlockAtlas, 0)));
        if (gPlayerItem[0] != 0 || atlasItem) {
            tri.flags |= rtHeldItemBit;
        }
        vec4 vertex = (gColor[0] + gColor[1] + gColor[2]) / 3.0;
        tri.flags |= rtStorePlayerTexture(vertex) << 16u;
    }
    rtTriangles[id] = tri;
#if SIMPLE_DIMENSION == 0 && (ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0)
    // World-lit ordinary triangles already request this exact atlas rectangle.
    // A near triangle can still receive a water reflection outside those light tiles.
    // The existing proof rechecks sprite opacity and leaves new requests cold.
    if (!litTriangle && isEyeInWater == 0 && WATER_REFLECTION_STRENGTH > 0.0
        && gViewOccluder[0] != 0 && gViewOccluder[1] != 0 && gViewOccluder[2] != 0
        && gCaster[0] < 0.5 && (tri.flags & (23u | rtTriangleLavaBit)) == 0u
        && (tri.tint >> 24u) == 255u) {
        wlSpriteState(tri);
    }
#endif
}
