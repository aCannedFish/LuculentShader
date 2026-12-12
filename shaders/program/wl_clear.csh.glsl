// Clear the current capture bank and refresh opacity proofs before native shadow draws.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_geometry.glsl"
#include "/lib/rt/lava_light_storage.glsl"
#include "/lib/rt/receiver_queue.glsl"
#if SIMPLE_DIMENSION == -1 && ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0
#define WL_DENSE_GROUP_RANGE
#include "/lib/rt/dense_group_range.glsl"
#endif
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(8192, 1, 1);
uniform sampler2D rtBlockAtlas;

// Recheck each recently used sprite rectangle against this frame's native
// mip zero. Animated holes and atlas changes are visible before shadow draws.
void wlCheckSprite(uint slot) {
    uvec4 request = wlSpriteProof[slot];
    if (frameCounter <= 1 || request.w + 1u != uint(frameCounter)) {
        wlSpriteProof[slot] = uvec4(0u);
        return;
    }
    uint key = request.x - 1u;
    ivec2 first = ivec2(key & 65535u, key >> 16u);
    ivec2 last = ivec2(request.y & 65535u, request.y >> 16u);
    ivec2 size = textureSize(rtBlockAtlas, 0);
    if (request.x == 0u || any(greaterThanEqual(first, last)) ||
        any(greaterThan(last - first, ivec2(64))) || any(greaterThan(last, size))) {
        wlSpriteProof[slot].z = 0u;
        return;
    }
    bool opaque = true;
    uint signature = 2166136261u;
    for (int y = first.y; y < last.y; ++y) {
        for (int x = first.x; x < last.x; ++x) {
            vec4 texel = texelFetch(rtBlockAtlas, ivec2(x, y), 0);
            opaque = opaque && texel.a >= 0.999;
            signature = (signature ^ packUnorm4x8(texel)) * 16777619u;
        }
    }
    wlSpriteProof[slot].z = max(signature & ~wlOpaqueSpriteBit, 1u) | (opaque ? wlOpaqueSpriteBit : 0u);
}

void main() {
    uint i = gl_GlobalInvocationID.x;
    uint bank = uint(frameCounter) & 1u;
    if (i < wlSpriteCount)
        wlCheckSprite(i);
    if (i < wlSourceCount) {
#ifdef WL_DENSE_GROUP_RANGE
        wlPreviousSource[i] = wlSources[i].xz;
#endif
        wlSources[i] = uvec4(0u);
        wlSourceBounds[i] = uvec2(0u);
        wlSourceBoundsZ[i] = 0u;
        wlEmitterAnchor[i] = 0u;
    }
    if (i < 8u * wlTileCount) wlShadeMasks[i] = uvec2(0u);
    if (i < wlReceiverCount) {
        wlReceiverKeys[i] = 0u;
        wlFaceMasks[i] = 0u;
    }
    if (i < wlTileCount) {
#ifdef WL_DENSE_GROUP_RANGE
        // The preceding capture indexed its geometry with this bank's keys.
        wlPriorShadow[i] = uvec4(wlShadowBounds[i].xyz, wlLitKeys[bank * wlTileCount + i]);
        wlShadowBounds[i] = uvec4(0u);
        wlChangedLevels[i] = uvec2(0u);
#endif
        wlSourceTiles[i] = uvec2(0u);
        wlGeometryHash[i] = 0u;
        wlSourceHash[i] = uvec2(0u);
        wlLitKeys[bank * wlTileCount + i] = 0u;
        wlSupport[bank * wlTileCount + i] = uvec2(0u);
        if (frameCounter <= 1)
            wlLitKeys[(1u - bank) * wlTileCount + i] = 0u;
        wlGroupHeads[i] = 0u;
        wlGroupFlags[i] = 0u;
        wlMissingGeometry[i] = 0u;
        // Only last frame's lit tiles can receive geometry this frame.
        if (frameCounter > 1 && i < min(wlCounts[2u + 1u - bank], wlTileCount)) {
            uint tile = wlLitList[(1u - bank) * wlTileCount + i];
            for (uint k = 0u; k < 64u; ++k)
                wlBinHeads[tile * 64u + k] = 0u;
        }
    }
    if (i == 0u) {
#if SIMPLE_DIMENSION != 1 && ENABLE_COLOURED_LIGHTING == 1
        rtLavaFieldStamp = 0u;
#endif
        wlCounts[0] = 0u;
        wlCounts[1] = 0u;
        wlCounts[2u + bank] = 0u;
        for (int k = 4; k < 16; ++k)
            wlCounts[k] = 0u;
    }
}
