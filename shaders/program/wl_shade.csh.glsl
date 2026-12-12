// Trace each receiver toward its contributing emitters, then cache diffuse lobes and RGB visibility.
#include "/lib/lighting/local_volume.glsl"
#include "/lib/rt/world_geometry.glsl"
#include "/lib/rt/world_cache.glsl"
#if SIMPLE_DIMENSION == -1 && ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0
#define WL_DENSE_GROUP_RANGE
#include "/lib/rt/dense_group_range.glsl"
#include "/lib/rt/receiver_reach.glsl"
#include "/lib/rt/changed_paths.glsl"
#include "/lib/rt/bin_packets.glsl"
#endif
uniform sampler2D rtBlockAtlas;
#include "/lib/rt/receiver_queue.glsl"
#ifdef WL_DENSE_OPTICAL_DISPATCH
#include "/lib/rt/dense_demand_storage.glsl"
#endif
layout(local_size_x = 64) in;
// Keep the dispatch size. Independent octants of a lit tile run in parallel.
#ifdef WL_DENSE_OPTICAL_DISPATCH
const ivec3 workGroups = ivec3(4096, 1, 1);
#else
const ivec3 workGroups = ivec3(1024, 8, 1);
#endif

#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
// Compile the normal path without moment state or panel ray arithmetic.
// The Nether optical fallback already runs only for crowded scenes and
// accepts both record types in a single recovery dispatch.
#if defined(WL_AREA_DISPATCH) || defined(WL_DENSE_OPTICAL_DISPATCH)
const bool wlAcceptPanels = true;
#else
const bool wlAcceptPanels = false;
#endif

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
    int glassId = rtGlassMaterial(tri.flags);
    if (glassId != 0) {
        // The native triangle bounds its support, including an entirely
        // clear atlas texel. Oblique transmission uses the angle in glass.
        high = d;
        vec3 normal = normalize(cross(tri.ab, tri.ac));
        attenuation = glassBlocksLight(glassId) ? vec3(0.0) : rtGlassTransfer(glassId, dot(ray, normal));
        return true;
    }
    if ((tri.flags & 8u) != 0u) {
        high = d;
        attenuation = vec3(0.0);
        return true;
    }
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

#ifdef WL_DENSE_GROUP_RANGE
// Intersect the segment's axis intervals with the conservative bounds of
// 32 triangles at once. Only surviving bits require an actual triangle read.
uint wlPacketCandidates(uint base, uvec3 lower, uvec3 upper) {
    uint bits = 0xffffffffu;
    for (int axis = 0; axis < 3; ++axis) {
        uint offset = base + uint(axis) * 16u;
        bits &= wlBinLinks[offset + upper[axis]].x;
        bits &= wlBinLinks[offset + 15u - lower[axis]].y;
    }
    return bits;
}

bool wlTracePackets(uint header, uint emitter, vec3 start, vec3 ray, float end, ivec3 bin,
                    inout float low, inout vec3 transfer, out uint blocker) {
    blocker = 0u;
    vec3 origin = start - vec3(2 * bin - ivec3(floor(cameraPosition)));
    vec3 first = origin + ray * low;
    vec3 last = origin + ray * end;
    uvec3 lower = wlBinBands(min(first, last) - 0.002);
    uvec3 upper = wlBinBands(max(first, last) + 0.002);
    uint packets = wlBinLinks[header].y;
    while (low < end) {
        float nearest = end;
        vec3 colour = vec3(1.0);
        bool found = false;
        for (uint i = 0u; i < packets; ++i) {
            uint base = header + 1u + i * wlPacketWords;
            uint bits = wlPacketCandidates(base, lower, upper);
            while (bits != 0u) {
                uint lane = uint(findLSB(bits));
                bits &= bits - 1u;
                uint id = wlBinLinks[base + wlPacketIds + (lane >> 1u)][lane & 1u];
                vec3 tr;
                if (!wlHit(wlTriangles[id], emitter, start, ray, low, nearest, tr)) continue;
                if (all(equal(tr, vec3(0.0)))) {
                    blocker = id + 1u;
                    return false;
                }
                colour = tr;
                found = true;
            }
        }
        if (!found) break;
        transfer *= colour;
        low = nearest + 0.001;
    }
    return true;
}
#endif

// Intersect exact triangles once per two-block interval. A glass crossing at
// a shared bin edge advances the lower bound for the next interval as well.
bool wlTraceBin(uint head, uint emitter, vec3 start, vec3 ray, float end, ivec3 bin,
                inout float low, inout vec3 transfer, out uint blocker) {
#ifdef WL_DENSE_GROUP_RANGE
    if (head > wlBinLinkLimit)
        return wlTracePackets(head - wlBinLinkLimit, emitter, start, ray, end, bin, low, transfer, blocker);
#endif
    blocker = 0u;
    while (head != 0u && low < end) {
        float nearest = end;
        vec3 colour = vec3(1.0);
        bool found = false;
        for (uint node = head; node != 0u;) {
            uvec2 item = wlBinLinks[node - 1u];
            vec3 tr;
            if (wlHit(wlTriangles[item.y], emitter, start, ray, low, nearest, tr)) {
                if (all(equal(tr, vec3(0.0)))) {
                    blocker = item.y + 1u;
                    return false;
                }
                colour = tr;
                found = true;
            }
            node = item.x;
        }
        if (!found) break;
        transfer *= colour;
        low = nearest + 0.001;
    }
    return true;
}

// Visit compact faces at each block crossing; omit block steps only after
// verifying that no compact boundary can occur inside the remaining bin.
vec3 wlTransmission(ivec3 cell, vec3 ray, float distance, uint emitter, out uvec2 blocker) {
    blocker = uvec2(0u);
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
    uint binData = 0u;
    float low = 0.001;
    float afterGlass = low;
    float binExit = 0.0;
    while (low < distance) {
        ivec3 bin = walk >> 1;
        if (any(notEqual(bin, lastBin))) {
            ivec3 tileCell = bin >> 2;
            if (any(notEqual(tileCell, lastTile))) {
                tile = wlFindLit(tileCell, bank);
                if (tile >= wlTileCount)
                    return vec3(0.0);
                lastTile = tileCell;
            }
            // A new emitter can reach a previously uncaptured part of a tile.
            // Such a bin has unknown visibility until the next shadow draw.
            if (!wlSupportsBin(tile, bank, bin)) return vec3(0.0);
            binData = wlBinHeads[wlBinAddress(tile, bin)];
            ivec3 parity = walk & 1;
            ivec3 remaining = mix(parity, 1 - parity, greaterThan(direction, ivec3(0)));
            vec3 exitT = next + stride * vec3(remaining);
            binExit = min(exitT.x, min(exitT.y, exitT.z));
            afterGlass = max(afterGlass, low);
            uint triangle = 0u;
            if (!wlTraceBin(binData & wlBinNodeMask, emitter, start, ray,
                            min(binExit + 0.0001, distance), bin, afterGlass, transfer, triangle)) {
                blocker.x = triangle;
                return vec3(0.0);
            }
            lastBin = bin;
        }
        if ((binData & ~wlBinNodeMask) == 0u) {
            if (binExit >= distance) return transfer;
            vec3 steps = floor(max(vec3(0.0), (vec3(binExit + 0.000001) - next) / stride + 1.0));
            walk += direction * ivec3(steps);
            next += stride * steps;
            low = max(low, binExit - 0.0001);
            continue;
        }
        float crossT = min(next.x, min(next.y, next.z));
        if (crossT >= distance)
            return transfer;
        bvec3 advance = lessThanEqual(next, vec3(crossT + 0.000001));
        vec3 crossing = start + ray * crossT;
        for (int axis = 0; axis < 3; ++axis) {
            if (!advance[axis])
                continue;
            int offset = (walk[axis] & 1) + int(direction[axis] > 0);
            if ((binData & wlBinPlane(axis, offset)) == 0u)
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
            if (wlFaceContains(mask, clamp(vec2(local[(axis + 1) % 3], local[(axis + 2) % 3]), 0.0, 1.0))) {
                blocker = uvec2(wlKey(faceCell), (uint(axis) << 4u) | mask);
                return vec3(0.0);
            }
        }
        walk += direction * ivec3(advance);
        next += stride * vec3(advance);
        low = max(low, crossT - 0.0001);
    }
    return transfer;
}

// Neighbouring points on one emitter often see the same blocker. Test the
// new ray against that exact face or alpha-tested triangle before traversing
// the scene again. A miss always runs the complete visibility query.
bool wlSameBlocker(uvec2 blocker, ivec3 receiver, vec3 ray, float distance, uint emitter) {
    if (blocker.x == 0u || distance < 0.002) return false;
    if (blocker.y == 0u) {
        vec3 start = vec3(receiver - ivec3(floor(cameraPosition))) + 0.5;
        vec3 tr;
        float high = distance;
        return wlHit(wlTriangles[blocker.x - 1u], emitter, start, ray, 0.001, high, tr)
            && all(equal(tr, vec3(0.0)));
    }
    int axis = int(blocker.y >> 4u);
    if (abs(ray[axis]) < 1e-8) return false;
    ivec3 face = wlPosition(blocker.x, receiver);
    vec3 local = vec3(receiver - face) + 0.5;
    float t = -local[axis] / ray[axis];
    if (t < 0.001 || t >= distance) return false;
    local += ray * t;
    vec2 uv = vec2(local[(axis + 1) % 3], local[(axis + 2) % 3]);
    if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) return false;
    return wlFaceContains(blocker.y & 15u, uv);
}

// Recolour an unchanged light path without tracing its visibility again.
vec3 wlToEmitter(uint index, uint key, ivec3 receiver, out vec3 extent) {
    ivec3 cell = wlPosition(key, receiver);
    cell.y = wlSourceHeight[index];
    if (wlAcceptPanels && wlAreaLight(wlSources[index]))
        return vec3(cell - receiver) + wlAreaCentre(wlSources[index].w >> 19u, extent) - 0.5;
    uvec3 bounds = uvec3(wlSourceBounds[index], wlSourceBoundsZ[index]);
    vec3 centre = wlEmitterCentre(bounds, wlEmitterAnchor[index], extent);
    return vec3(cell - receiver) + centre - 0.5;
}

// The diffuse solve stays directional. A separate first moment represents
// the broad specular response of dense faces after actual RGB transmission.
vec3 wlFieldFlux;
vec3 wlFieldDirection;
float wlFieldInverse;
float wlFieldVariance;
uint wlFieldHead;

void wlAddDirection(inout vec3 lobes[6], uvec4 source, vec3 ray, float distance, vec3 flux,
                    vec3 extent) {
    if (wlAcceptPanels && wlAreaLight(source)) {
        float weight = dot(flux, vec3(0.2126, 0.7152, 0.0722));
        float inverse = 1.0 / max(distance, 0.5);
        wlFieldFlux += flux;
        wlFieldDirection += weight * ray;
        wlFieldInverse += weight * inverse;
        wlFieldVariance += weight * min(0.25, dot(extent, extent) * 0.0625 * inverse * inverse);
    }
    for (int face = 0; face < 6; ++face) {
        float cosine = ray[face / 2] * ((face & 1) == 0 ? 1.0 : -1.0);
        lobes[face] += flux * (0.35 + 0.65 * max(cosine, 0.0));
    }
}

// A uniform square grid of quadrature points prevents an artificial
// four-block beat. Nudge the points inside their owner at lattice ties.
vec3 wlPanelOffset(vec3 extent) {
    return 0.25 * extent - 0.0005 * step(vec3(3.5), extent);
}

// Reconstruct the angular distribution from the known panel. The RGB
// transfer already includes the total power and the four shadow queries.
// Normalise the angular weights so full and partial replay agree exactly.
void wlAccumulateLobes(inout vec3 lobes[6], uvec4 source, vec3 ray, float distance, vec3 transfer,
                       vec3 extent) {
    vec3 rgb = unpackUnorm4x8(source.z).rgb;
    vec3 flux = rgb * rgb * transfer;
    if (!wlAcceptPanels || !wlAreaLight(source)) {
        wlAddDirection(lobes, source, ray, distance, flux * lpvSourceEnergy(distance, float(source.y)), extent);
        return;
    }
    int axis = int((source.w >> 23u) & 3u);
    int a = (axis + 1) % 3;
    vec3 offset = wlPanelOffset(extent);
    vec3 delta = ray * distance;
    vec3 tangent = vec3(0.0);
    tangent[a] = offset[a];
    vec3 bitangent = offset - tangent;
    mat4x3 points = mat4x3(delta - offset, delta + tangent - bitangent,
                          delta - tangent + bitangent, delta + offset);
    vec4 lengths = vec4(length(points[0]), length(points[1]), length(points[2]), length(points[3]));
    vec4 weights;
    for (int i = 0; i < 4; ++i)
        weights[i] = lpvSourceEnergy(lengths[i], float(source.y)) / lengths[i];
    weights /= max(dot(weights, vec4(1.0)), 1e-16);
    for (int i = 0; i < 4; ++i)
        wlAddDirection(lobes, source, points[i] / lengths[i], lengths[i], flux * weights[i], extent * 0.5);
}

// All area-light samples lie within this box. Use the native bin certificate
// to answer the entire bundle at once when no opaque or transparent surface
// can meet it. A bin that has not been captured forces the ordinary ray path.
bool wlEmptyBeam(ivec3 cell, vec3 firstPoint, vec3 lastPoint) {
    const float guard = 0.00012;
    vec3 low = min(vec3(0.5), firstPoint) - guard;
    vec3 high = max(vec3(0.5), lastPoint) + guard;
    ivec3 first = (cell + ivec3(floor(low))) >> 1;
    ivec3 last = (cell + ivec3(floor(high))) >> 1;
    ivec3 span = last - first + 1;
    if (span.x * span.y * span.z > 8) return false;
    uint bank = 1u - (uint(frameCounter) & 1u);
    ivec3 previousTile = (first >> 2) - 1;
    uint slot = wlTileCount;
    for (int z = first.z; z <= last.z; ++z) {
        for (int y = first.y; y <= last.y; ++y) {
            for (int x = first.x; x <= last.x; ++x) {
                ivec3 bin = ivec3(x, y, z);
                ivec3 tile = bin >> 2;
                if (any(notEqual(tile, previousTile))) {
                    slot = wlFindLit(tile, bank);
                    if (slot >= wlTileCount) return false;
                    previousTile = tile;
                }
                if (!wlSupportsBin(slot, bank, bin)) return false;
                uint data = wlBinHeads[wlBinAddress(slot, bin)];
                if ((data & wlBinNodeMask) != 0u) return false;
                if (data == 0u) continue;
                ivec3 origin = bin * 2 - cell;
                for (int axis = 0; axis < 3; ++axis) {
                    int minimum = max(int(ceil(low[axis])) - origin[axis], 0);
                    int maximum = min(int(floor(high[axis])) - origin[axis], 2);
                    for (int plane = minimum; plane <= maximum; ++plane) {
                        if ((data & wlBinPlane(axis, plane)) != 0u) return false;
                    }
                }
            }
        }
    }
    return true;
}

// Publish a link only after the entire payload fits in the current bank.
bool wlReserveVisibility(uint rid, uint size, out uint writeIndex) {
    uint offset = atomicAdd(wlCounts[9], size);
    if (offset > wlContributionLimit - size) {
        wlHistory[rid % wlReceiverCount].w |= 0x80000000u;
        atomicOr(wlCounts[7], 64u);
        return false;
    }
    writeIndex = (uint(frameCounter) & 1u) * wlContributionLimit + offset;
    return true;
}

// Store an optional source-table hint alongside the original native identity.
void wlAppendVisibility(uint rid, ivec3 receiver, uint emitter, uint sourceSlot, uvec2 transfer) {
    ivec3 delta = wlPosition(emitter, receiver) - receiver;
    uvec3 encoded = uvec3(delta + 16);
    uint steps = uint(clamp(round(wlUnpack(transfer).r * 4.0), 1.0, 4.0));
    bool scalar = all(equal(transfer, wlPack(vec3(float(steps) * 0.25))));
    uint bits = encoded.x | (encoded.y << 5u) | (encoded.z << 10u) | ((steps - 1u) << 15u);
    uint previous = wlFirstContribution[rid];
    if (scalar && previous == 0u) {
        wlFirstContribution[rid] = wlInlineVisibility | bits;
        return;
    }
    uint writeIndex;
    if (!wlReserveVisibility(rid, scalar ? 1u : 2u, writeIndex)) return;
    if (!scalar) {
        bits |= 1u << 17u;
        wlVisibilityNodes[writeIndex + 1u] = transfer;
    }
    if (sourceSlot < wlSourceCount) {
        previous |= wlVisibilitySlotValid | ((sourceSlot & 15u) << 24u);
        bits |= (sourceSlot >> 4u) << 18u;
    }
    wlVisibilityNodes[writeIndex] = uvec2(previous, bits);
    wlFirstContribution[rid] = writeIndex + 1u;
}

// Keep physical visibility records available for colour and occlusion
// changes, but let raster consumers bypass the entire dense list.
void wlStoreTransfer(uint rid, ivec3 cell, uint key, uint hint, uvec2 transfer, bool field) {
    uint ordinary = wlFirstContribution[rid];
    if (field) wlFirstContribution[rid] = wlFieldHead;
    wlAppendVisibility(rid, cell, key, hint, transfer);
    if (field) {
        wlFieldHead = wlFirstContribution[rid];
        wlFirstContribution[rid] = ordinary;
    }
}

// Reuse unchanged moments verbatim. A colour change or partial visibility
// update instead integrates the retained and refreshed records together.
void wlPublishField(uint rid, uint cached) {
    if (!wlAcceptPanels || wlFieldHead == 0u) return;
    uint first;
    if (!wlReserveVisibility(rid, 3u, first)) return;
    wlVisibilityNodes[first] = uvec2(wlFirstContribution[rid], wlFieldHead);
    if (cached != 0u) {
        uint old = wlFieldIndex(cached);
        wlVisibilityNodes[first + 1u] = wlVisibilityNodes[old + 1u];
        wlVisibilityNodes[first + 2u] = wlVisibilityNodes[old + 2u];
    } else {
        float scale = 1.0 / max(dot(wlFieldFlux, vec3(0.2126, 0.7152, 0.0722)), 1e-12);
        vec3 mean = wlFieldDirection * scale;
        float variance = wlFieldVariance * scale + 0.5 * max(0.0, 1.0 - dot(mean, mean));
        wlVisibilityNodes[first + 1u] = uvec2(packHalf2x16(wlFieldFlux.rg),
            packHalf2x16(vec2(wlFieldFlux.b, variance)));
        wlVisibilityNodes[first + 2u] = uvec2(packHalf2x16(mean.xy),
            packHalf2x16(vec2(mean.z, wlFieldInverse * scale)));
    }
    wlFirstContribution[rid] = wlFieldRoot | (first + 1u);
}

#ifdef WL_PLANAR_VISIBILITY
// Each invocation builds its receiver's plane prefix separately. This lets
// adjacent receivers match planes even across different scalar occluders.
uint wlPlaneHead;
uint wlPlaneTail;
uint wlVisibleLevels;

void wlAppendPlane(uint rid, uvec2 header, uvec2 mask) {
    uint writeIndex;
    if (!wlReserveVisibility(rid, 2u, writeIndex)) return;
    header.x = (header.x & ~wlVisibilityNextMask) | wlPlaneHead;
    wlVisibilityNodes[writeIndex] = header;
    wlVisibilityNodes[writeIndex + 1u] = mask;
    if (wlPlaneHead == 0u) wlPlaneTail = writeIndex;
    wlPlaneHead = wlPlaneLink | (writeIndex + 1u);
}

// Join the two lists only after both are complete. The oldest plane always
// starts with a zero next link and may now point directly to an inline tail.
void wlPublishPlanes(uint rid) {
    if (wlPlaneHead == 0u) return;
    wlVisibilityNodes[wlPlaneTail].x |= wlFirstContribution[rid];
    wlFirstContribution[rid] = wlPlaneHead;
}

// The first eligible lamp fixes the colour and height. Never mix different
// emitters into a bit, even when only part of a cached group changes colour.
bool wlAddPlaneMember(ivec3 cell, uint index, uvec4 source, inout uvec2 plane,
                      inout uvec2 mask, inout uint firstMember) {
    ivec3 emitter = wlPosition(source.x, cell);
    uvec2 header = wlPlanarHeader(emitter, cell, source.z);
    if (plane.x == 0u) {
        plane = header;
        firstMember = index;
    }
    if (any(notEqual(plane, header))) return false;
    int position = (emitter.x & 7) + 8 * (emitter.z & 7);
    mask[position >> 5] |= 1u << uint(position & 31);
    return true;
}

// A singleton is cheaper in the ordinary scalar representation.
void wlStorePlane(uint rid, ivec3 cell, uvec2 plane, uvec2 mask, uint firstMember) {
    if (plane.x == 0u) return;
    if (bitCount(mask.x) + bitCount(mask.y) == 1)
        wlAppendVisibility(rid, cell, wlSources[firstMember].x, firstMember, wlPack(vec3(1.0)));
    else
        wlAppendPlane(rid, plane, mask);
}
#endif

// Complementary compact triangles cover the entire opaque unit face.
bool wlCompleteOpaqueFace(uint mask) {
    return (mask & 9u) == 9u || (mask & 6u) == 6u;
}

// Collect the six receiver boundaries that the original DDA would test in
// its first bin. One compact face can reject many unrelated emitter bundles.
uint wlReceiverOpaqueFaces(ivec3 receiver, uint slot, uint previousBank) {
    ivec3 bin = receiver >> 1;
    uint tile = wlFindLit(bin >> 2, previousBank);
    if (tile >= wlTileCount || !wlSupportsBin(tile, previousBank, bin)) return 0u;
    uint planes = wlBinHeads[wlBinAddress(tile, bin)] & ~wlBinNodeMask;
    if (planes == 0u) return 0u;

    uint ownFaces = wlFaceMasks[slot];
    uint opaqueFaces = 0u;
    for (int axis = 0; axis < 3; ++axis) {
        int offset = receiver[axis] & 1;
        uint shift = uint(4 * axis);
        if ((planes & wlBinPlane(axis, offset)) != 0u && wlCompleteOpaqueFace((ownFaces >> shift) & 15u))
            opaqueFaces |= 1u << uint(2 * axis);
        if ((planes & wlBinPlane(axis, offset + 1)) == 0u) continue;
        ivec3 neighbour = receiver;
        ++neighbour[axis];
        uint neighbourSlot = wlFindReceiver(neighbour);
        if (neighbourSlot < wlReceiverCount && wlCompleteOpaqueFace((wlFaceMasks[neighbourSlot] >> shift) & 15u))
            opaqueFaces |= 1u << uint(2 * axis + 1);
    }
    return opaqueFaces;
}

// Reject a bundle only when every tap crosses the same opaque face in
// its interior and before the ray endpoint, even for oblique panels.
bool wlOpaqueFaceBlocksBundle(uint faces, vec3 delta, vec3 radius, int axis, int a, int b) {
    uint side = uint(2 * axis + int(delta[axis] > 0.0));
    if ((faces & (1u << side)) == 0u) return false;
    float major = abs(delta[axis]);
    float transverse = max(abs(delta[a]) + radius[a], abs(delta[b]) + radius[b]);
    return major > 0.50025 && transverse < 0.9995 * major;
}

#if SIMPLE_DIMENSION == -1 && ENABLE_COLOURED_LIGHTING == 1
#include "/lib/rt/tile_blocker.glsl"
#endif

// Integrate the visible projected extent of each native emitter. Degenerate
// projected axes collapse to their centre and require no duplicate rays.
void wlEvaluateTile(uint tile, ivec3 receiver, uint rid, uint opaqueFaces, inout vec3 lobes[6]) {
#ifdef WL_PLANAR_VISIBILITY
    uvec2 plane = uvec2(0u);
    uvec2 mask = uvec2(0u);
    uint firstMember = 0u;
#endif
#if SIMPLE_DIMENSION == -1 && ENABLE_COLOURED_LIGHTING == 1
    bool shareTileBlocker = wlCounts[0] >= wlTileBlockerMinimumSources;
    uvec2 rememberedFace = uvec2(0u);
    uint rememberedSource = 0u;
#endif
    for (uint member = wlSourceTiles[tile].y & wlLightLinkMask; member != 0u;) {
        uint index = member - 1u;
        uvec4 source = wlSources[index];
        member = source.w & wlLightLinkMask;
#ifdef WL_DENSE_GROUP_RANGE
        if (wlPartialSolve && !wlChangedPath(wlPosition(source.x, receiver), receiver)) continue;
#endif
        vec3 range;
        vec3 delta = wlToEmitter(index, source.x, receiver, range);
        float distance = length(delta);
        if (distance >= float(source.y))
            continue;
        vec3 ray = distance > 0.0 ? delta / distance : vec3(0.0, 1.0, 0.0);
        // Fixed samples on the emitting patch produce a widening penumbra.
        // Each sample follows its own visibility ray, including through glass.
        vec3 absRay = abs(ray);
        int axis = absRay.x > max(absRay.y, absRay.z) ? 0 : (absRay.y > absRay.z ? 1 : 2);
        bool area = wlAcceptPanels && wlAreaLight(source);
        if ((source.w & (wlFieldSourceBit | wlFaceSourceBit)) != 0u) {
            int faceAxis = int((source.w >> 23u) & 3u);
            float side = (source.w & (1u << 25u)) != 0u ? 1.0 : -1.0;
            if (side * delta[faceAxis] >= 0.0) continue;
            if (area) axis = faceAxis;
        }
        int a = (axis + 1) % 3, b = (axis + 2) % 3;
        vec3 tr = vec3(0.0);
        int width = range[a] > 0.0 ? 2 : 1;
        int height = range[b] > 0.0 ? 2 : 1;
        int taps = width * height;
        vec3 radius = vec3(0.0);
        if (area) radius = wlPanelOffset(range);
        else {
            radius[a] = 0.27 * range[a];
            radius[b] = 0.27 * range[b];
        }
#ifdef WL_DENSE_GROUP_RANGE
        bool needsPath = false;
#endif
        if (opaqueFaces != 0u && wlOpaqueFaceBlocksBundle(opaqueFaces, delta, radius, axis, a, b))
            continue;
        if (!area && taps > 1 && wlEmptyBeam(receiver, 0.5 + delta - radius, 0.5 + delta + radius)) {
            tr = vec3(1.0);
        } else {
#if SIMPLE_DIMENSION == -1 && ENABLE_COLOURED_LIGHTING == 1
            if (rememberedFace.x != 0u && wlTileBlockerAdjacent(rememberedSource, source.x)
                && wlTileBlockerCoversBundle(rememberedFace, receiver, delta, radius)) continue;
#endif
            uvec2 blocker = uvec2(0u);
            for (int k = 0; k < taps; ++k) {
                vec3 aim = delta;
                aim[a] += (k % width) == 0 ? -radius[a] : radius[a];
                aim[b] += (k / width) == 0 ? -radius[b] : radius[b];
                float d = length(aim);
                vec3 direction = aim / max(d, 0.0001);
                uint owner = source.x;
                float weight = 1.0;
                if (area) {
                    if (d >= float(source.y)) continue;
                    // Exclude only the physical block under this quadrature
                    // point. Glass, actors and the other blocks still occlude.
                    ivec3 sampleCell = receiver + ivec3(floor(aim + 0.5));
                    sampleCell[axis] = wlPosition(source.x, receiver)[axis];
                    owner = wlKey(sampleCell);
                    weight = range[a] * range[b] * abs(direction[axis]) * lpvSourceEnergy(d, float(source.y));
                }
                if (!wlSameBlocker(blocker, receiver, direction, d, owner)) {
                    tr += weight * wlTransmission(receiver, direction, d, owner, blocker);
#ifdef WL_DENSE_GROUP_RANGE
                    // Only a compact face proves a fixed blocker. Keep all
                    // triangle, glass and uncertain paths, even at zero RGB.
                    needsPath = needsPath || blocker.y == 0u;
#endif
#if SIMPLE_DIMENSION == -1 && ENABLE_COLOURED_LIGHTING == 1
                    if (shareTileBlocker && blocker.y != 0u) {
                        // Only an actual traversal may start or extend reuse.
                        if (all(equal(blocker, rememberedFace))
                            || (rememberedFace.x == 0u && wlTileBlockerAvailable(blocker, receiver, 1u - (uint(frameCounter) & 1u)))) {
                            rememberedFace = blocker;
                            rememberedSource = source.x;
                        }
                    }
#endif
                }
            }
            tr /= float(taps);
            if (area) tr *= 1.0 - smoothstep(float(source.y) - 1.0, float(source.y), distance);
        }
#ifdef WL_DENSE_GROUP_RANGE
        if (needsPath || any(greaterThan(tr, vec3(0.0)))) {
            // Only points inside the native 15-block support were traced.
            wlReachNegative = max(wlReachNegative, min(radius - delta, vec3(15.5)));
            wlReachPositive = max(wlReachPositive, min(radius + delta, vec3(15.5)));
        }
#endif
        if (max(tr.x, max(tr.y, tr.z)) <= 0.0)
            continue;
        uvec2 packedTransfer = wlPack(tr);
#ifdef WL_DENSE_GROUP_RANGE
        // Record geometric visibility, including lamps whose RGB happens
        // to be black now but can brighten without a new visibility query.
        wlVisibleLevels |= wlLevelBit(source.y);
#endif
        wlAccumulateLobes(lobes, source, ray, distance, wlUnpack(packedTransfer), range);
        if (area) {
            wlStoreTransfer(rid, receiver, source.x, index, packedTransfer, true);
            continue;
        }
#ifdef WL_PLANAR_VISIBILITY
        // Keep the inline tail. Only group exact, equally coloured unit faces
        // after their own occlusion tests and directional accumulation.
        if (shareTileBlocker && source.y == 15u && wlFirstContribution[rid] != 0u
            && all(equal(range, vec3(1.0, 0.0, 1.0))) && wlSourceBounds[index].y == 65536u
            && all(equal(packedTransfer, wlPack(vec3(1.0))))
            && wlAddPlaneMember(receiver, index, source, plane, mask, firstMember))
            continue;
#endif
        wlAppendVisibility(rid, receiver, source.x, index, packedTransfer);
    }
#ifdef WL_PLANAR_VISIBILITY
    wlStorePlane(rid, receiver, plane, mask, firstMember);
#endif
}

// A change of radiant colour keeps geometric visibility valid. Resolve each
// member against this frame's source table before updating the diffuse lobes.
uint wlRecolourVisible(ivec3 cell, uint emitterKey, uint hint, uvec2 transfer, inout vec3 lobes[6]) {
    uint resolved;
    uvec4 light = wlResolveVisibilitySource(hint, emitterKey, resolved);
    if (resolved < wlSourceCount) {
#ifdef WL_DENSE_GROUP_RANGE
        wlVisibleLevels |= wlLevelBit(light.y);
#endif
        vec3 extent;
        vec3 delta = wlToEmitter(resolved, light.x, cell, extent);
        float distance = length(delta);
        vec3 ray = distance > 0.0 ? delta / distance : vec3(0.0, 1.0, 0.0);
        wlAccumulateLobes(lobes, light, ray, distance, wlUnpack(transfer), extent);
    }
    return resolved;
}

void wlShadeReceiver(uint slot, ivec3 cell, uint group, uint bank) {
#ifdef WL_LATE_RECEIVER_DISPATCH
    if ((wlHistory[slot].w & 0x7fffffffu) == uint(frameCounter)
        && wlHistory[slot].x == wlKey(cell)) return;
#endif
    ivec3 tile = cell >> 3;
    uint rid = bank * wlReceiverCount + slot;
    uint oldRid = (1u - bank) * wlReceiverCount + slot;
    wlFirstContribution[rid] = 0u;
    wlFieldHead = 0u;
    wlFieldFlux = vec3(0.0);
    wlFieldDirection = vec3(0.0);
    wlFieldInverse = 0.0;
    wlFieldVariance = 0.0;
#ifdef WL_PLANAR_VISIBILITY
    wlPlaneHead = 0u;
#endif
#ifdef WL_DENSE_GROUP_RANGE
    // The probe pass retains the complete geometry signature in X.
    uvec3 signature = wlTileSignature[group].wyz;
#else
    uvec3 signature = wlTileSignature[group].xyz;
#endif
    uvec4 old = wlHistory[slot];
#ifdef WL_DENSE_GROUP_RANGE
    // Reuse only follows a matching shape, visibility and frame below.
    // A colour change on an entirely invisible level then has no effect.
    bool recolour = (wlPreviousColour[slot] & wlChangedLevels[group].y) != 0u;
    wlVisibleLevels = 0u;
    bool dense = wlCounts[0] >= wlDenseGroupMinimumSources;
    bool checkPaths = (wlGroupFlags[group] & wlCheckDynamicPaths) != 0u;
    uint oldReach = wlReceiverReach[slot];
    uint baseSignature = signature.x;
    if (checkPaths && (oldReach & wlReachValid) != 0u)
        signature.x += wlPathSignature(cell, oldReach);
    wlReachNegative = vec3(0.0);
    wlReachPositive = vec3(0.0);
#else
    bool recolour = wlPreviousColour[slot] != signature.z;
    wlPreviousColour[slot] = signature.z;
#endif
    wlHistory[slot] = uvec4(wlReceiverKeys[slot], signature.xy, uint(frameCounter));
    vec3 lobes[6];
    for (int face = 0; face < 6; ++face) lobes[face] = vec3(0.0);
    bool consecutive = frameCounter > 1 && old.x == wlReceiverKeys[slot]
        && old.z == signature.y && old.w + 1u == uint(frameCounter);
    bool reuse = consecutive && old.y == signature.x;
#ifdef WL_DENSE_GROUP_RANGE
    bool sameMode = dense == ((oldReach & wlReachValid) != 0u);
    reuse = reuse && sameMode;
    wlPartialSolve = false;
    if (consecutive && dense && sameMode && !reuse && checkPaths) {
        wlPartialSolve = wlPrepareChange(cell, oldReach, old.y - baseSignature);
        // A four-block face may extend two blocks beyond the stored
        // representative. Both sides of partial replay use this same bound.
        if (wlAcceptPanels && wlPartialSolve && (wlGroupFlags[group] & wlAreaGroupBit) != 0u)
            wlChangeExtent += vec3(4.0);
        // Rebuild all diffuse lobes from retained and retraced transfers together.
        recolour = recolour || wlPartialSolve;
        reuse = wlPartialSolve;
    }
#endif
    if (reuse) {
#ifdef WL_MEASURE_RECEIVER_STATS
        atomicAdd(wlCounts[11], 1u);
#endif
        uint previousHead = wlFirstContribution[oldRid];
        // With unchanged light colour the six lobes are already current. A
        // lone scalar head contains no pointer into the previous frame's bank.
        if (!recolour && (previousHead & wlInlineVisibility) != 0u) {
            wlFirstContribution[rid] = previousHead;
            return;
        }
        uint cached = wlAcceptPanels ? previousHead & wlFieldRoot : 0u;
        uint fieldList = 0u;
        bool readingField = false;
        if (cached != 0u) {
            cached = previousHead;
            uvec2 lists = wlVisibilityNodes[wlFieldIndex(previousHead)];
            previousHead = lists.x;
            fieldList = lists.y;
        }
        for (uint head = previousHead; head != 0u || fieldList != 0u;) {
            if (head == 0u) {
                head = fieldList;
                fieldList = 0u;
                readingField = true;
            }
            uint index;
            uvec2 item = wlLoadVisibilityNode(head, index);
            head = wlVisibilityNext(item);
#ifdef WL_PLANAR_VISIBILITY
            if ((item.x & wlPlanarFlag) != 0u) {
                uvec2 mask = wlVisibilityNodes[index + 1u];
                if (!recolour) {
                    wlAppendPlane(rid, item, mask);
                    continue;
                }
                ivec3 base = wlPlanarOrigin(item, cell);
                uvec2 full = wlPack(vec3(1.0));
                // The shape signature still matches. Repack the new RGBs so a
                // uniform colour change does not leave a permanent scalar list.
                uvec2 updatedPlane = uvec2(0u);
                uvec2 updatedMask = uvec2(0u);
                uint firstMember = 0u;
                while (any(notEqual(mask, uvec2(0u)))) {
                    ivec3 emitterCell = base + wlTakePlanarOffset(mask);
                    if (wlPartialSolve && wlChangedPath(emitterCell, cell)) continue;
                    uint key = wlKey(emitterCell);
                    uint resolved = wlRecolourVisible(cell, key, wlSourceCount, full, lobes);
                    if (resolved < wlSourceCount && wlAddPlaneMember(cell, resolved,
                        wlSources[resolved], updatedPlane, updatedMask, firstMember))
                        continue;
                    wlAppendVisibility(rid, cell, key, resolved, full);
                }
                wlStorePlane(rid, cell, updatedPlane, updatedMask, firstMember);
                continue;
            }
#endif
            uint emitterKey = wlVisibilityKey(item, cell);
#ifdef WL_DENSE_GROUP_RANGE
            if (wlPartialSolve && wlChangedPath(wlVisibilityCell(item, cell), cell)) continue;
#endif
            uint emitter = wlVisibilitySlot(item);
            uvec2 transfer = wlVisibilityValue(index, item.y);
            if (recolour) emitter = wlRecolourVisible(cell, emitterKey, emitter, transfer, lobes);
            wlStoreTransfer(rid, cell, emitterKey, emitter, transfer, readingField);
        }
#ifdef WL_DENSE_GROUP_RANGE
        if (!wlPartialSolve) wlPublishPlanes(rid);
        reuse = !wlPartialSolve;
#endif
        if (reuse) {
            wlPublishField(rid, recolour ? 0u : cached);
            if (recolour) {
                for (int face = 0; face < 6; ++face)
                    wlLobes[slot * 6u + uint(face)] = wlPack(lobes[face]);
#ifdef WL_MEASURE_RECEIVER_STATS
                atomicAdd(wlCounts[13], 1u);
#endif
            }
            return;
        }
    }
    uint opaqueFaces = wlReceiverOpaqueFaces(cell, slot, 1u - bank);
    if ((wlGroupFlags[group] & wlGroupCrowded) == 0u) {
        ivec3 octant = (cell >> 2) & 1;
        uint bit = 1u << uint(16 + octant.x + 2 * octant.y + 4 * octant.z);
#ifdef WL_DENSE_GROUP_RANGE
        bool useFineSupport = wlCounts[0] >= wlDenseGroupMinimumSources;
        ivec3 bin = (cell >> 1) & 3;
        uint binBit = 1u << uint(bin.x + 4 * bin.y + 16 * (bin.z & 1));
#endif
        for (uint n = wlGroupHeads[group]; n != 0u;) {
            uint link = n - 1u;
            uvec2 item = wlGroupLinks[link];
            n = item.x;
            if ((item.y & bit) == 0u) continue;
#ifdef WL_DENSE_GROUP_RANGE
            // The producer uses the same emitter centres and radius as the
            // per-lamp guard, with an expanded bound for the entire bin.
            bool complete = (item.y & (bit << 8u)) != 0u;
            if (useFineSupport && !complete && (wlDenseGroupSupport[link][bin.z >> 1] & binBit) == 0u) continue;
#endif
            wlEvaluateTile(item.y & (wlTileCount - 1u), cell, rid, opaqueFaces, lobes);
        }
    } else {
        // A crowded adjacency list still visits all physical source tiles.
        for (int j = 0; j < 125; ++j) {
            uint other = wlFindSourceTile(tile + ivec3(j % 5, (j / 5) % 5, j / 25) - 2);
            if (other < wlTileCount)
                wlEvaluateTile(other, cell, rid, opaqueFaces, lobes);
        }
    }
#ifdef WL_PLANAR_VISIBILITY
    wlPublishPlanes(rid);
    wlPreviousColour[slot] = wlVisibleLevels;
    uint reach = dense ? wlPackReach() : 0u;
    wlReceiverReach[slot] = reach;
    if (checkPaths)
        wlHistory[slot].y = baseSignature + wlPathSignature(cell, reach);
#endif
    wlPublishField(rid, 0u);
    for (int k = 0; k < 6; ++k)
        wlLobes[slot * 6u + uint(k)] = wlPack(lobes[k]);
}

#ifdef WL_DENSE_OPTICAL_DISPATCH
void main() {
    uint record = gl_WorkGroupID.x;
    if (!wlDenseActive() || record >= min(wlDenseState.z, wlDenseCapacity)
        || wlDenseOptics.x != wlDenseOpaqueComplete || wlDenseOptics.y == wlDenseOpticalComplete) return;
    uvec4 pending = wlDensePending[record];
    if (pending.w != wlDenseState.x) return;
    int lane = int(gl_LocalInvocationID.x);
    if ((pending[1 + (lane >> 5)] & (1u << uint(lane & 31))) == 0u) return;
    uint group = pending.x >> 3u;
    int octant = int(pending.x & 7u);
    uint bank = uint(frameCounter) & 1u;
    ivec3 tile = wlPosition(wlLitKeys[bank * wlTileCount + group], ivec3(floor(cameraPosition)) >> 3);
    ivec3 offset = 4 * ivec3(octant & 1, (octant >> 1) & 1, octant >> 2);
    ivec3 cell = tile * 8 + offset + ivec3(lane & 3, (lane >> 2) & 3, lane >> 4);
    uint slot = wlFindReceiver(cell);
    if (slot < wlReceiverCount && wlReceiverHeight[slot] == cell.y)
        wlShadeReceiver(slot, cell, group, bank);
}
#else
// Each workgroup shades a single 4x4x4 octant. The original cell mask
// selects exactly the same receivers in both the early and the late pass.
void main() {
    uint bank = uint(frameCounter) & 1u;
    uint count = wlCounts[2u + bank];
    ivec3 reference = ivec3(floor(cameraPosition)) >> 3;
    int lane = int(gl_LocalInvocationID.x);
    int octant = int(gl_WorkGroupID.y);
    ivec3 inside = ivec3(lane & 3, (lane >> 2) & 3, lane >> 4);
    ivec3 corner = ivec3(octant & 1, (octant >> 1) & 1, octant >> 2) * 4;

    for (uint i = gl_WorkGroupID.x; i < count; i += gl_NumWorkGroups.x) {
        uint group = wlLitList[bank * wlTileCount + i];
        uint mask = wlShadeMasks[8u * group + uint(octant)][lane >> 5];
        if ((mask & (1u << uint(lane & 31))) == 0u) continue;
        // Both dispatches read the same queue. Ownership is exclusive,
        // including when the source-link arena falls back to a tile scan.
        bool field = (wlGroupFlags[group] & wlAreaGroupBit) != 0u;
        if (field != wlAcceptPanels) continue;

        ivec3 tile = wlPosition(wlLitKeys[bank * wlTileCount + group], reference);
        ivec3 cell = tile * 8 + corner + inside;
        uint slot = wlFindReceiver(cell);
        if (slot < wlReceiverCount && wlReceiverHeight[slot] == cell.y)
            wlShadeReceiver(slot, cell, group, bank);
    }
}
#endif
#else
void main() {}
#endif
