#include "/lib/rt/world_faces.glsl"
uniform sampler2D rtBlockAtlas;

// Sodium may batch masked sprites with solid terrain. Request a proof for the
// exact atlas rectangle used by the ray, including resource-pack replacements.
// Cold, oversized and colliding entries keep the full alpha-tested triangle.
uint wlSpriteState(RtTriangle tri) {
    vec2 a = unpackUnorm2x16(tri.uvA);
    vec2 b = unpackUnorm2x16(tri.uvB);
    vec2 c = unpackUnorm2x16(tri.uvC);
    vec2 size = vec2(textureSize(rtBlockAtlas, 0));
    // Packed UV boundaries can overshoot an atlas texel by a fraction. At
    // this inset even a bilinear corner retains > 0.1 alpha from opaque texels.
    ivec2 first = ivec2(floor(min(a, min(b, c)) * size + 0.125));
    ivec2 last = ivec2(ceil(max(a, max(b, c)) * size - 0.125));
    first = clamp(first, ivec2(0), ivec2(size) - 1);
    last = clamp(max(last, first + 1), ivec2(1), ivec2(size));
    ivec2 extent = last - first;
    if (any(lessThanEqual(extent, ivec2(0))) || any(greaterThan(extent, ivec2(64))))
        return 0u;
    uint key = 1u + uint(first.x) + (uint(first.y) << 16u);
    uint end = uint(last.x) + (uint(last.y) << 16u);
    uint slot = wlHash(key ^ wlHash(end)) & (wlSpriteCount - 1u);
    for (int n = 0; n < 4; ++n) {
        uvec4 proof = wlSpriteProof[slot];
        if (proof.x == key && proof.y == end) {
            if (proof.w != uint(frameCounter))
                atomicExchange(wlSpriteProof[slot].w, uint(frameCounter));
            return proof.z;
        }
        if (proof.x == 0u) {
            uint previous = atomicCompSwap(wlSpriteProof[slot].x, 0u, key);
            if (previous == 0u) {
                wlSpriteProof[slot].y = end;
                wlSpriteProof[slot].w = uint(frameCounter);
                return 0u;
            }
            // Concurrent requests for the same rectangle settle next frame.
            if (previous == key)
                return 0u;
        }
        slot = (slot + 1u) & (wlSpriteCount - 1u);
    }
    return 0u;
}

// Confirm the three distinct lattice corners, their common plane, both UV
// extents and opaque sprite coverage before replacing a native triangle.
bool wlStoreFace(RtTriangle tri, uint spriteState) {
    if ((tri.flags & 7u) != 0u || tri.actorAlpha != 0u || gCaster[0] > 1.5)
        return false;
    if ((spriteState & wlOpaqueSpriteBit) == 0u || unpackUnorm4x8(tri.tint).a < 0.999)
        return false;
    vec3 v[3] = vec3[3](tri.a, tri.a + tri.ab, tri.a + tri.ac);
    ivec3 c[3];
    for (int i = 0; i < 3; ++i) {
        c[i] = ivec3(round(v[i]));
        if (any(greaterThan(abs(v[i] - vec3(c[i])), vec3(0.00055))))
            return false;
    }
    ivec3 lo = min(c[0], min(c[1], c[2]));
    ivec3 hi = max(c[0], max(c[1], c[2]));
    ivec3 span = hi - lo;
    if (any(greaterThan(span, ivec3(1))) || span.x + span.y + span.z != 2)
        return false;
    int axis = span.x == 0 ? 0 : (span.y == 0 ? 1 : 2);
    int a = (axis + 1) % 3, b = (axis + 2) % 3;
    uint corners = 0u;
    for (int i = 0; i < 3; ++i)
        corners |= 1u << uint(c[i][a] - lo[a] + 2 * (c[i][b] - lo[b]));
    if (bitCount(corners) != 3)
        return false;
    uint slot = wlAddReceiver(lo + ivec3(floor(cameraPosition)));
    if (slot >= wlReceiverCount)
        return false;
    uint mask = (15u ^ corners) << uint(4 * axis);
    if (atomicOr(wlFaceMasks[slot], mask) == 0u)
        wlFaceList[atomicAdd(wlCounts[10], 1u)] = slot;
    return true;
}
// Test the actual submitted triangle bounds against last frame's emitting
// neighbourhoods. New light regions wait one draw for their visibility data.
bool wlTouchesLight(vec3 lo, vec3 hi) {
    ivec3 camera = ivec3(floor(cameraPosition));
    ivec3 a = (camera + ivec3(floor(lo - 0.001))) >> 3;
    ivec3 b = (camera + ivec3(floor(hi + 0.001))) >> 3;
    uint bank = 1u - (uint(frameCounter) & 1u);
    for (int z = a.z; z <= b.z; ++z)
        for (int y = a.y; y <= b.y; ++y)
            for (int x = a.x; x <= b.x; ++x)
                if (wlFindLit(ivec3(x, y, z), bank) < wlTileCount)
                    return true;
    return false;
}

// Store only interfaces that can block light. Hash their native geometry into
// the touched tiles so moved occluders invalidate matching irradiance records.
void wlStoreTriangle(RtTriangle tri, vec3 lo, vec3 hi) {
    if ((tri.flags & 4u) != 0u) {
        wlAddSurfaceReceivers(lo, hi);
        return;
    }
    bool actor = (tri.flags & 1u) != 0u;
    uint spriteState = actor ? 0u : wlSpriteState(tri);
    if (wlStoreFace(tri, spriteState))
        return;
    uint id = atomicAdd(wlCounts[4], 1u);
    bool stored = id < wlTriangleLimit;
    if (stored)
        wlTriangles[id] = tri;
    else
        atomicOr(wlCounts[7], 8u);

    ivec3 camera = ivec3(floor(cameraPosition));
    ivec3 a = (camera + ivec3(floor(lo - 0.001))) >> 3;
    ivec3 b = (camera + ivec3(floor(hi + 0.001))) >> 3;
    uint bank = 1u - (uint(frameCounter) & 1u);
    ivec3 vertex = camera * 32 + ivec3(round(tri.a * 32.0));
    uvec3 shape = uvec3(ivec3(round(tri.ab * 32.0))) ^ (uvec3(ivec3(round(tri.ac * 32.0))) * 127u);
    uint signature = wlHash(uint(vertex.x) ^ wlHash(uint(vertex.y)) ^ wlHash(uint(vertex.z) + 7u)) ^
                     wlHash(shape.x ^ wlHash(shape.y) ^ wlHash(shape.z)) ^ tri.uvA ^ tri.uvB ^
                     wlHash(tri.uvC) ^ tri.actorAlpha ^ tri.flags;
    if (!actor) {
        // UV and geometry can stay fixed while an animated hole or glass tint
        // changes. Re-evaluate cold or oversized sprites until proof exists.
        if (spriteState == 0u)
            signature ^= wlHash(uint(frameCounter));
        else if ((spriteState & wlOpaqueSpriteBit) == 0u || (tri.flags & 2u) != 0u)
            signature ^= spriteState;
        signature ^= (tri.flags & 2u) != 0u ? tri.tint : (tri.tint & 0xff000000u);
    } else if ((tri.flags & 2u) != 0u) {
        signature ^= tri.tint;
    }
    for (int z = a.z; z <= b.z; ++z) {
        for (int y = a.y; y <= b.y; ++y) {
            for (int x = a.x; x <= b.x; ++x) {
                uint tile = wlFindLit(ivec3(x, y, z), bank);
                if (tile >= wlTileCount)
                    continue;
                atomicAdd(wlGeometryHash[tile], wlHash(signature));
                if (!stored)
                    atomicOr(wlMissingGeometry[tile], 1u);
            }
        }
    }
}
