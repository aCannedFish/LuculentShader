// Trace each receiver toward its contributing emitters, then cache diffuse lobes and RGB visibility.
#include "/lib/lighting/local_volume.glsl"
#include "/lib/rt/world_geometry.glsl"
#include "/lib/rt/world_cache.glsl"
#include "/lib/rt/world_faces.glsl"
uniform sampler2D rtBlockAtlas;
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(4096, 1, 1);

#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
// Return the first native interface on this section of the local-light ray.
// Only the source's own triangles may be skipped at its endpoint.
bool wlHit(RtTriangle tri, uint emitter, vec3 start, vec3 ray, float low, inout float high,
           out vec3 attenuation) {
    if ((tri.flags & 1u) == 0u && tri.actorAlpha == emitter)
        return false;
    vec3 p = cross(ray, tri.ac);
    float det = dot(tri.ab, p);
    if (abs(det) < 1e-7)
        return false;
    vec3 t = start - tri.a;
    float u = dot(t, p) / det;
    if (u < -.00001 || u > 1.00001)
        return false;
    vec3 q = cross(t, tri.ab);
    float v = dot(ray, q) / det;
    if (v < -.00001 || u + v > 1.00001)
        return false;
    float d = dot(tri.ac, q) / det;
    if (d < low || d >= high)
        return false;
    vec4 colour = unpackUnorm4x8(tri.tint);
    if ((tri.flags & 1u) != 0u) {
        ivec2 bit = clamp(ivec2(vec2(u, v) * 4.0), ivec2(0), ivec2(3));
        if ((tri.actorAlpha & (1u << uint(bit.x + 4 * bit.y))) == 0u)
            return false;
    } else {
        vec2 uv = unpackUnorm2x16(tri.uvA) * (1.0 - u - v) + unpackUnorm2x16(tri.uvB) * u +
                  unpackUnorm2x16(tri.uvC) * v;
        colour *= textureLod(rtBlockAtlas, uv, 0.0);
        if (colour.a < 0.1)
            return false;
    }
    high = d;
    attenuation = (tri.flags & 2u) == 0u
                      ? vec3(0.0)
                      : mix(vec3(1.0), pow(max(colour.rgb, vec3(0.0)), vec3(1.1)), 0.65);
    return true;
}

// Visit compact faces at each block crossing and exact triangles in their
// two-block bins. Adjacent steps reuse the tile lookup and bin head.
vec3 wlTransmission(ivec3 cell, vec3 ray, float distance, uint emitter) {
    if (distance < 0.002)
        return vec3(1.0);
    vec3 start = vec3(cell - ivec3(floor(cameraPosition))) + 0.5;
    ivec3 walk = cell;
    ivec3 direction = ivec3(sign(ray));
    vec3 stride = 1.0 / max(abs(ray), vec3(1e-12));
    vec3 next = mix(vec3(1e20), stride * 0.5, notEqual(direction, ivec3(0)));
    vec3 transfer = vec3(1.0);
    uint bank = 1u - (uint(frameCounter) & 1u);
    ivec3 lastBin = (cell >> 1) + 1;
    ivec3 lastTile = (cell >> 3) + 1;
    uint tile = wlTileCount;
    uint head = 0u;
    float low = 0.001;
    while (low < distance) {
        ivec3 bin = walk >> 1;
        if (any(notEqual(bin, lastBin))) {
            ivec3 tileCell = bin >> 2;
            if (any(notEqual(tileCell, lastTile))) {
                tile = wlFindLit(tileCell, bank);
                if (tile >= wlTileCount || wlMissingGeometry[tile] != 0u)
                    return vec3(0.0);
                lastTile = tileCell;
            }
            head = wlBinHeads[wlBinAddress(tile, bin)];
            lastBin = bin;
        }
        float crossT = min(next.x, min(next.y, next.z));
        float limit = min(crossT + 0.0001, distance);
        while (head != 0u && low < limit) {
            float nearest = limit;
            vec3 colour = vec3(1.0);
            bool found = false;
            for (uint node = head; node != 0u;) {
                uvec2 item = wlBinLinks[node - 1u];
                vec3 tr;
                if (wlHit(wlTriangles[item.y], emitter, start, ray, low, nearest, tr)) {
                    if (all(equal(tr, vec3(0.0))))
                        return vec3(0.0);
                    colour = tr;
                    found = true;
                }
                node = item.x;
            }
            if (!found)
                break;
            transfer *= colour;
            low = nearest + 0.001;
        }
        if (crossT >= distance)
            return transfer;
        bvec3 advance = lessThanEqual(next, vec3(crossT + 0.000001));
        vec3 crossing = start + ray * crossT;
        for (int axis = 0; axis < 3; ++axis) {
            if (!advance[axis])
                continue;
            ivec3 faceCell = walk;
            if (direction[axis] > 0)
                faceCell[axis]++;
            uint slot = wlFindReceiver(faceCell);
            if (slot >= wlReceiverCount)
                continue;
            uint mask = (wlFaceMasks[slot] >> uint(4 * axis)) & 15u;
            if (mask == 0u)
                continue;
            vec3 local = crossing - vec3(faceCell - ivec3(floor(cameraPosition)));
            if (wlFaceContains(mask, clamp(vec2(local[(axis + 1) % 3], local[(axis + 2) % 3]), 0.0, 1.0)))
                return vec3(0.0);
        }
        walk += direction * ivec3(advance);
        next += stride * vec3(advance);
        low = max(low, crossT - 0.0001);
    }
    return transfer;
}

// Integrate the visible projected extent of each native emitter. Degenerate
// projected axes collapse to their centre and require no duplicate rays.
void wlEvaluateTile(uint tile, ivec3 receiver, uint rid, inout vec3 lobes[6]) {
    for (uint member = wlSourceTiles[tile].y; member != 0u;) {
        uint index = member - 1u;
        uvec4 source = wlSources[index];
        member = source.w;
        ivec3 light = wlPosition(source.x, receiver);
        light.y = wlSourceHeight[index];
        uvec3 bounds = uvec3(wlSourceBounds[index], wlSourceBoundsZ[index]);
        vec3 lo = vec3(findLSB(bounds)) / 16.0;
        vec3 hi = vec3(findMSB(bounds)) / 16.0;
        vec3 centre = (lo + hi) * 0.5;
        vec3 delta = vec3(light - receiver) + centre - 0.5;
        float distance = length(delta);
        if (distance >= float(source.y))
            continue;
        vec3 ray = distance > 0.0 ? delta / distance : vec3(0.0, 1.0, 0.0);
        // Fixed samples on the emitting patch produce a widening penumbra.
        // Each sample follows its own visibility ray, including through glass.
        vec3 range = hi - lo;
        vec3 absRay = abs(ray);
        int axis = absRay.x > max(absRay.y, absRay.z) ? 0 : (absRay.y > absRay.z ? 1 : 2);
        int a = (axis + 1) % 3, b = (axis + 2) % 3;
        vec3 tr = vec3(0.0);
        int width = range[a] > 0.0 ? 2 : 1;
        int height = range[b] > 0.0 ? 2 : 1;
        int taps = width * height;
        for (int k = 0; k < taps; ++k) {
            vec3 aim = delta;
            aim[a] += range[a] * ((k % width) == 0 ? -0.27 : 0.27);
            aim[b] += range[b] * ((k / width) == 0 ? -0.27 : 0.27);
            float d = length(aim);
            tr += wlTransmission(receiver, aim / max(d, 0.0001), d, source.x);
        }
        tr /= float(taps);
        if (max(tr.x, max(tr.y, tr.z)) <= 0.0)
            continue;
        vec3 rgb = unpackUnorm4x8(source.z).rgb;
        vec3 flux = rgb * rgb * lpvSourceEnergy(distance, float(source.y)) * tr;
        for (int k = 0; k < 6; ++k) {
            float cosine = ray[k / 2] * ((k & 1) == 0 ? 1.0 : -1.0);
            lobes[k] += flux * (0.35 + 0.65 * max(cosine, 0.0));
        }
        uint n = atomicAdd(wlCounts[9], 1u);
        if (n < wlContributionLimit) {
            uint prev = wlFirstContribution[rid];
            uint dest = (uint(frameCounter) & 1u) * wlContributionLimit + n;
            wlContributions[dest] = uvec4(prev, source.x, wlPack(tr));
            wlFirstContribution[rid] = dest + 1u;
        } else {
            // Diffuse lobes are complete. Retry the missing glossy entries on
            // the next frame rather than copying an incomplete list indefinitely.
            wlHistory[rid % wlReceiverCount].w = 0u;
            atomicOr(wlCounts[7], 64u);
        }
    }
}

void main() {
    uint i = gl_GlobalInvocationID.x;
    if (i >= min(wlCounts[6], wlReceiverCount))
        return;
    uint slot = wlReceiverList[i];
    ivec3 cell = wlPosition(wlReceiverKeys[slot], ivec3(floor(cameraPosition)));
    cell.y = wlReceiverHeight[slot];
    ivec3 tile = cell >> 3;
    uint group = wlFindLit(tile, uint(frameCounter) & 1u);
    uint bank = uint(frameCounter) & 1u;
    uint rid = bank * wlReceiverCount + slot;
    uint oldRid = (1u - bank) * wlReceiverCount + slot;
    wlFirstContribution[rid] = 0u;
    uvec2 signature = group < wlTileCount ? wlTileSignature[group] : uvec2(0u);
    uvec4 old = wlHistory[slot];
    wlHistory[slot] = uvec4(wlReceiverKeys[slot], signature, uint(frameCounter));
    if (frameCounter > 1 && old.x == wlReceiverKeys[slot] && all(equal(old.yz, signature)) &&
        old.w + 1u == uint(frameCounter)) {
        for (uint head = wlFirstContribution[oldRid]; head != 0u;) {
            uvec4 item = wlContributions[head - 1u];
            head = item.x;
            uint next = atomicAdd(wlCounts[9], 1u);
            if (next >= wlContributionLimit) {
                wlHistory[slot].w = 0u;
                atomicOr(wlCounts[7], 64u);
                break;
            }
            uint dest = bank * wlContributionLimit + next;
            wlContributions[dest] = uvec4(wlFirstContribution[rid], item.yzw);
            wlFirstContribution[rid] = dest + 1u;
        }
        atomicAdd(wlCounts[11], 1u);
        return;
    }
    vec3 lobes[6];
    for (int k = 0; k < 6; ++k)
        lobes[k] = vec3(0.0);
    if (group < wlTileCount) {
        if (wlGroupOverflow[group] == 0u) {
            for (uint n = wlGroupHeads[group]; n != 0u;) {
                uvec2 item = wlGroupLinks[n - 1u];
                wlEvaluateTile(item.y, cell, rid, lobes);
                n = item.x;
            }
        } else {
            // A crowded adjacency list still visits all physical source tiles.
            for (int j = 0; j < 125; ++j) {
                uint other = wlFindSourceTile(tile + ivec3(j % 5, (j / 5) % 5, j / 25) - 2);
                if (other < wlTileCount)
                    wlEvaluateTile(other, cell, rid, lobes);
            }
        }
    }
    for (int k = 0; k < 6; ++k)
        wlLobes[slot * 6u + uint(k)] = wlPack(lobes[k]);
}
#else
void main() {}
#endif
