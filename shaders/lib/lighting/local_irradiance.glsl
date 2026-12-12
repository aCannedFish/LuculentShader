#ifndef SIMPLE_CONVENTIONAL_GI_GLSL
#define SIMPLE_CONVENTIONAL_GI_GLSL
#if GI_QUALITY > 0
#if defined(RT_TRANS_GI_FRAGMENT) && GI_QUALITY == 1 && RT_OPTICS_STRIDE > 1 && DEBUG_VIEW == 0
#define RT_TRANS_GI_VERTEX_INPUT
#endif
#if defined(RT_TRANS_GI_VERTEX_INPUT) || defined(RT_TRANS_GI_VERTEX_GATHER)
// Reconstruct the material's diffuse response with its fragment normal.
vec3 rtIrradianceDirection(vec3 lobes[6], vec3 normal) {
    vec3 energy = vec3(0.0);
    for (int axis = 0; axis < 3; ++axis) {
        float cosine2 = normal[axis] * normal[axis];
        if (cosine2 >= 0.0001) energy += cosine2 * lobes[axis * 2 + int(normal[axis] < 0.0)];
    }
    return energy;
}
#endif

#ifdef RT_TRANS_GI_VERTEX_INPUT
in vec3 vTranslucentIrradiance[6];
vec3 giSurfaceIrradiance(vec3 viewPosition, vec3 normalView) {
    vec3 normal = normalize(mat3(gbufferModelViewInverse) * normalView);
    return rtIrradianceDirection(vTranslucentIrradiance, normal);
}
#else
#include "/lib/rt/probes.glsl"
#include "/lib/rt/trace.glsl"

// A tap describes the eight probe links from one actually captured air-cell
// centre. Different groups can contain the same world probe at a different bit.
#ifdef RT_GI_SCALAR_ONLY
#define RtLinkBits uint
#define RtChannels float
#define RtWeighted vec2
#define rtSurfaceLinkWords(cell) rtProbeLinks[(cell)]
#else
#define RtLinkBits uvec3
#define RtChannels vec3
#define RtWeighted vec4
#define rtSurfaceLinkWords(cell) rtReadProbeLinks(cell)
#endif
struct RtSurfaceTap {
    RtLinkBits links;
    float weight;
    uint corners;
};

bool rtSameLinkGroup(ivec3 base) {
    ivec4 group = rtLinkGroups[rtProbeIndex(base)];
    return group.w == frameCounter + 1 && all(equal(group.xyz, base));
}

// Reuse a native connection only while its exact world group is current.
bool rtProbeCachedStep(ivec3 a, ivec3 b, int axis) {
    ivec3 source = min(a, b);
    if (!rtSameLinkGroup(rtProbeBase(source))) return false;
    return (rtProbeAdjacent[rtProbeLinkIndex(source)] & (1u << uint(axis))) != 0u;
}

bool rtProbeCachedCorner(ivec3 home, ivec3 tap, int a, int b) {
    if (all(equal(home, tap))) return true;
    if (home[a] == tap[a]) return rtProbeCachedStep(home, tap, b);
    if (home[b] == tap[b]) return rtProbeCachedStep(home, tap, a);
    ivec3 alongA = home;
    ivec3 alongB = home;
    alongA[a] = tap[a];
    alongB[b] = tap[b];
    return (rtProbeCachedStep(home, alongA, a) && rtProbeCachedStep(alongA, tap, b))
        || (rtProbeCachedStep(home, alongB, b) && rtProbeCachedStep(alongB, tap, a));
}

vec3 rtTapDelta(vec3 point, ivec3 cell, ivec3 cameraCell) {
    return vec3(cell - cameraCell) + 0.5 - point;
}

bool rtDirectTapDelta(vec3 point, vec3 delta) {
    float distance = length(delta);
    if (distance <= 0.002) return true;
    RtHit hit;
    return rtSceneHit(point, delta / distance, distance - 0.001, true, hit) == RT_CLEAR;
}

bool rtDirectTap(vec3 point, ivec3 cell, ivec3 cameraCell) {
    return rtDirectTapDelta(point, rtTapDelta(point, cell, cameraCell));
}

#ifdef RT_GI_HOME_INTERIOR
// The receiver and its own cell centre lie in the same convex inset. The
// entire segment is clear when the current native index covers that interior.
bool rtHomeInteriorClear(vec3 point) {
    vec3 fraction = fract(point);
    if (any(lessThan(fraction, vec3(rtCellInteriorMargin)))
            || any(greaterThan(fraction, vec3(1.0 - rtCellInteriorMargin)))) return false;
    if (rtFrame != uint(frameCounter) + 1u || (rtOverflow & 2u) != 0u) return false;
    ivec3 bin = rtBin(point);
    if (!rtInGrid(bin)) return false;
    ivec3 cell = ivec3(floor(point)) & 1;
    uint interior = 1u << uint(1 + cell.x + 2 * cell.y + 4 * cell.z);
    uint state = rtBinState[rtBinIndex(bin)];
    // Preserve the original ray's incomplete result when its linked-list
    // budget is insufficient, even if the native inset itself is empty.
    return (state & (rtBinOverflowBit | interior)) == 0u
        && (state >> rtBinLinkShift) <= uint(rtBinLimit);
}
#endif

// Align the packed tap to the receiver's eight probe corners. The validity
// mask excludes corners that belong to only one of the neighbouring groups.
void rtAlignSurfaceTap(inout RtSurfaceTap tap, ivec3 delta) {
    if (any(greaterThan(abs(delta), ivec3(1)))) return;

    uint corners = 0xffu;
    if (delta.x != 0) corners &= delta.x > 0 ? 0x55u : 0xaau;
    if (delta.y != 0) corners &= delta.y > 0 ? 0x33u : 0xccu;
    if (delta.z != 0) corners &= delta.z > 0 ? 0x0fu : 0xf0u;

    int offset = 4 * (delta.x + 2 * delta.y + 4 * delta.z);
    tap.links = offset >= 0 ? tap.links >> uint(offset) : tap.links << uint(-offset);
    tap.corners = corners;
}

void rtGatherSurfaceTaps(vec3 point, ivec3 cameraCell, vec3 geometryNormal,
                         ivec3 home, ivec3 base, RtLinkBits links, bool forceCheck,
                         bool checkedHome, out RtSurfaceTap taps[4], out bool identical) {
    vec3 magnitude = abs(geometryNormal);
    int axis = magnitude.x >= max(magnitude.y, magnitude.z) ? 0 : (magnitude.y >= magnitude.z ? 1 : 2);
    int a = (axis + 1) % 3;
    int b = (axis + 2) % 3;
    vec3 grid = point - 0.5;
    grid[axis] = floor(point[axis]);
    ivec3 first = cameraCell + ivec3(floor(grid));
    vec2 f = fract(vec2(grid[a], grid[b]));
    ivec3 cells[4];
    identical = !forceCheck;
    for (int i = 0; i < 4; ++i) {
        ivec3 cell = first;
        cell[a] += i & 1;
        cell[b] += i >> 1;
        vec2 selection = vec2(i & 1, i >> 1);
        vec2 weight = mix(1.0 - f, f, selection);
        ivec3 group = rtProbeBase(cell);
        // The caller already validated this receiver's world group and loaded its links.
        bool sameGroup = all(equal(group, base));
        bool ready = sameGroup || rtSameLinkGroup(group);
        RtLinkBits measured = RtLinkBits(0u);
        if (ready) {
            measured = all(equal(cell, home)) ? links : rtSurfaceLinkWords(rtProbeLinkIndex(cell));
        }
        taps[i] = RtSurfaceTap(measured, ready ? weight.x * weight.y : 0.0, 0u);
        cells[i] = cell;
        bool commonValue = measured == RtLinkBits(0u) || measured == RtLinkBits(0xffffffffu);
        if (taps[i].weight > 0.0 && (measured != links || (!commonValue && !sameGroup)))
            identical = false;
    }
    if (identical) return;

    // A probe can contribute from a neighbouring tap only if the short native
    // segment to this fragment is unoccluded. Two segments with a clear joint
    // cannot carry light from inside a sealed box to its exterior.
    bool homeOpen = false;
    if (!forceCheck) {
#ifdef RT_GI_HOME_INTERIOR
        homeOpen = rtHomeInteriorClear(point);
#endif
        if (!homeOpen) {
            vec3 delta = rtTapDelta(point, home, cameraCell);
            // The original partial-block ray uses a different floating-point
            // expression. Reuse it only when its exact direction inputs match.
            bool reused = checkedHome
                && all(equal(floatBitsToUint(0.5 - fract(point)), floatBitsToUint(delta)));
            homeOpen = reused || rtDirectTapDelta(point, delta);
        }
    }
    for (int i = 0; i < 4; ++i) {
        if (taps[i].weight <= 0.0) continue;
        // A clear world-space chain protects the same sealed-room property.
        // If the chain fails, the original short segment can still be clear.
        bool connected = homeOpen && rtProbeCachedCorner(home, cells[i], a, b);
        if (!connected && !rtDirectTap(point, cells[i], cameraCell)) {
            taps[i].weight = 0.0;
            continue;
        }
        rtAlignSurfaceTap(taps[i], base - rtProbeBase(cells[i]));
    }
}

RtWeighted rtInterpolatedLink(RtSurfaceTap taps[4], int corner) {
    RtChannels contribution = RtChannels(0.0);
    float total = 0.0;
    uint mask = 1u << uint(corner);
    uint shift = 4u * uint(corner);
    for (int i = 0; i < 4; ++i) {
        float weight = (taps[i].corners & mask) != 0u ? taps[i].weight : 0.0;
        RtChannels value = RtChannels((taps[i].links >> shift) & 15u) / 15.0;
        contribution += weight * value;
        total += weight;
    }
    return RtWeighted(contribution / max(total, 0.00001), total);
}

// The link window scrolls by four cells. At a handoff keep only the region
// shared by both windows. Between handoffs the two overlap weights crossfade,
// leaving usable space in each outer strip instead of fixing a smaller radius.
float rtGiCoverage(vec3 relative, ivec3 cameraCell, out bool interior) {
    // At least three probe intervals away all spatial and scheduling weights
    // saturate to one, including the two corners on either side of the sample.
    interior = all(equal(lpvShape(), rtExtent))
            && all(lessThanEqual(abs(relative - fract(cameraPosition)), vec3(rtExtent / 2 - 12)));
    if (interior) return 1.0;
    ivec3 first = (rtProbeBase(cameraCell) - rtProbeCount / 2) * 4 + 2;
    vec3 grid = vec3(cameraCell - first) + relative;
    vec3 extent = vec3(rtProbeCount * 4);
    vec3 previousBorder = min(grid, extent - grid - 4.0);
    vec3 nextBorder = min(grid - 4.0, extent - grid);
    vec3 phase = (vec3((cameraCell - 2) & 3) + fract(cameraPosition)) * 0.25;
    vec3 support = mix(smoothstep(vec3(0.0), vec3(2.0), previousBorder),
                       smoothstep(vec3(0.0), vec3(2.0), nextBorder), smoothstep(0.0, 1.0, phase));
    return min(support.x, min(support.y, support.z));
}

// For a knot k, store the interval of camera positions relative to 4*k
// in which both its ring slot and its native occupancy cell can be used.
// The window scheduler uses floor(camera/4); the occupancy test locates
// floor(4*k+2.5) within the volume centred on the integer camera cell.
vec3 rtGiKnotSupport(vec3 cameraFromKnot) {
    vec3 halfRing = vec3(rtProbeCount * 2);
    vec3 halfCapture = vec3(rtExtent / 2);
    vec3 first = max(4.0 - halfRing, 3.0 + halfCapture - vec3(lpvShape()));
    vec3 end = min(4.0 + halfRing, 3.0 + halfCapture);
    return smoothstep(vec3(0.0), vec3(4.0), min(cameraFromKnot - first, end - cameraFromKnot));
}

// The opaque raster pass only needs the coverage to decide whether to
// publish its terrain inputs; it does not consume the probe corner weights.
bool rtGiMayContribute(vec3 relative, ivec3 cameraCell) {
    ivec3 first = (rtProbeBase(cameraCell) - rtProbeCount / 2) * 4 + 2;
    vec3 grid = vec3(cameraCell - first) + relative;
    vec3 extent = vec3(rtProbeCount * 4);
    // The two smoothstep ramps are positive only inside their open intervals.
    // At the exact handoff the previous support alone is active.
    vec3 phase = (vec3((cameraCell - 2) & 3) + fract(cameraPosition)) * 0.25;
    vec3 blend = smoothstep(0.0, 1.0, phase);
    vec3 lo = mix(vec3(0.0), vec3(4.0), greaterThanEqual(blend, vec3(1.0)));
    vec3 hi = mix(extent - 4.0, extent, greaterThan(blend, vec3(0.0)));
    return all(greaterThan(grid,lo)) && all(lessThan(grid,hi));
}

// The geometric normal chooses the start of the ray. The shaded normal only
// steers the lobes, so a normal map cannot move a receiver through a wall.
#ifdef RT_TRANS_GI_VERTEX_GATHER
#define RT_GI_EMPTY return
void rtGiAtVertex(vec3 viewPosition, vec3 receiverNormal, out vec3 lobes[6]) {
    for (int i = 0; i < 6; ++i) lobes[i] = vec3(0.0);
#else
#define RT_GI_EMPTY return vec3(0.0)
vec3 rtGiAtReceiver(vec3 viewPosition, vec3 normal, vec3 receiverNormal) {
#endif
    vec3 position = (gbufferModelViewInverse * vec4(viewPosition, 1.0)).xyz + receiverNormal * 0.025;
    ivec3 cameraCell = ivec3(floor(cameraPosition));
    vec3 relative = position + fract(cameraPosition);
    ivec3 cell = cameraCell + ivec3(floor(relative));
    bool interior;
    float coverage = rtGiCoverage(relative, cameraCell, interior);
    if (coverage <= 0.0) RT_GI_EMPTY;

    ivec3 base = rtProbeBase(cell);
    if (!rtSameLinkGroup(base)) RT_GI_EMPTY;
#if SIMPLE_DIMENSION == -1
    // Adjacent cells adjust visibility to these same eight corners. When
    // all six lobes at each are black, even a direct recovery ray adds zero.
    if ((rtProbeAdjacent[rtProbeLinkIndex(cell)] & rtDarkProbeGroup) != 0u) RT_GI_EMPTY;
#endif
    RtLinkBits links = rtSurfaceLinkWords(rtProbeLinkIndex(cell));
    ivec3 nativeCell = cell - lpvOrigin(cameraPosition);
    bool traceFromSurface = false;
    bool checkedHome = lpvVoxel(nativeCell) != 0u && !lpvFullCubeGeometry(nativeCell);
    if (checkedHome) {
        vec3 toCentre = 0.5 - fract(relative);
        float d = length(toCentre);
        RtHit hit;
        traceFromSurface = d > 0.002
            && rtSceneHit(relative, toCentre / max(d, 0.002), d - 0.001, true, hit) != RT_CLEAR;
    }
    RtSurfaceTap taps[4];
    bool identical;
    rtGatherSurfaceTaps(relative, cameraCell, receiverNormal, cell, base, links,
                         traceFromSurface, checkedHome, taps, identical);
    if (links == RtLinkBits(0u) && identical) RT_GI_EMPTY;
    vec3 f = (vec3(cameraCell - (base * 4 + 2)) + relative) * 0.25;
    vec3 lowerWeight = 1.0 - f;
    vec3 upperWeight = f;
    if (!interior) {
        vec3 cameraFromBase = vec3(cameraCell - base * 4) + fract(cameraPosition);
        lowerWeight *= rtGiKnotSupport(cameraFromBase);
        upperWeight *= rtGiKnotSupport(cameraFromBase - 4.0);
    }
#ifndef RT_TRANS_GI_VERTEX_GATHER
    vec3 energy = vec3(0.0);
#endif
    float weightSum = 0.0;
    for (int i = 0; i < rtInterpolationCorners; ++i) {
        ivec3 corner = rtProbeCorner(i);
        ivec3 key = base + corner;
        int slot = rtProbeIndex(key);
        vec3 transfer = vec3((links >> uint(4 * i)) & 15u) / 15.0;
        if (!identical) {
            RtWeighted filtered = rtInterpolatedLink(taps, i);
#ifdef RT_GI_SCALAR_ONLY
            transfer = vec3(filtered.x);
            float confidence = smoothstep(0.0, 0.25, filtered.y);
#else
            transfer = filtered.rgb;
            float confidence = smoothstep(0.0, 0.25, filtered.a);
#endif
            // A thin native model can isolate a fragment from every tap.
            // Continue with its own native ray as the last taps disappear.
            if (confidence < 1.0) {
                if (!rtProbeValid(key, slot)) continue;
                vec3 delta = rtProbeRelative(key, slot, cameraCell) - relative;
                float d = length(delta);
                vec3 direct = d <= 0.002 ? vec3(1.0) : rtVisibility(relative, delta / d, d - 0.001);
                transfer = mix(direct, transfer, confidence);
            }
        }
        if (max(transfer.r, max(transfer.g, transfer.b)) <= 0.0) continue;
        vec3 weights = mix(lowerWeight, upperWeight, vec3(corner));
        float weight = weights.x * weights.y * weights.z;
#ifdef RT_TRANS_GI_VERTEX_GATHER
        for (int face = 0; face < 6; ++face) {
            lobes[face] += weight * transfer * rtProbes[slot].energy[face].rgb;
        }
#else
        for (int axis = 0; axis < 3; ++axis) {
            float cosine2 = normal[axis] * normal[axis];
            if (cosine2 < 0.0001) continue;
            int face = axis * 2 + int(normal[axis] < 0.0);
            energy += weight * cosine2 * transfer * rtProbes[slot].energy[face].rgb;
        }
#endif
        // Retiring a probe gradually also retires its normalization weight.
        weightSum += weight * smoothstep(0.0, 0.25, max(transfer.r, max(transfer.g, transfer.b)));
    }
    // Keep the supported probes normalized in open space. Fade the gain
    // continuously as visibility vanishes so a lone path cannot form a ridge.
    float missingWeight = 1.0 - clamp(weightSum, 0.0, 1.0);
    float normalizer = weightSum + 0.15 * missingWeight * missingWeight;
    float intensity = GI_STRENGTH * coverage / normalizer;
#ifdef RT_TRANS_GI_VERTEX_GATHER
    for (int face = 0; face < 6; ++face) lobes[face] *= intensity;
#else
    return energy * intensity;
#endif
}
#undef RT_GI_EMPTY

vec3 giSurfaceIrradiance(vec3 viewPosition, vec3 normalView) {
    vec3 normal = normalize(mat3(gbufferModelViewInverse) * normalView);
#ifdef RT_TRANS_GI_VERTEX_GATHER
    vec3 lobes[6];
    rtGiAtVertex(viewPosition, normal, lobes);
    return rtIrradianceDirection(lobes, normal);
#elif defined(WL_TERRAIN_RECEIVER)
    return rtGiAtReceiver(viewPosition, normal, wlTerrainGeometricNormal);
#else
    return rtGiAtReceiver(viewPosition, normal, normal);
#endif
}
#endif
#endif
#endif
