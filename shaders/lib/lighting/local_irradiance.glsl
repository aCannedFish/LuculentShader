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
    ivec3 base;
    RtLinkBits links;
    float weight;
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

bool rtDirectTap(vec3 point, ivec3 cell, ivec3 cameraCell) {
    vec3 delta = vec3(cell - cameraCell) + 0.5 - point;
    float distance = length(delta);
    if (distance <= 0.002) return true;
    RtHit hit;
    return rtSceneHit(point, delta / distance, distance - 0.001, true, hit) == RT_CLEAR;
}

void rtGatherSurfaceTaps(vec3 point, ivec3 cameraCell, vec3 geometryNormal,
                         ivec3 base, RtLinkBits links, bool forceCheck,
                         out RtSurfaceTap taps[4], out bool identical) {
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
        bool ready = rtSameLinkGroup(group);
        RtLinkBits measured = ready ? rtSurfaceLinkWords(rtProbeLinkIndex(cell)) : RtLinkBits(0u);
        taps[i] = RtSurfaceTap(group, measured, ready ? weight.x * weight.y : 0.0);
        cells[i] = cell;
        bool commonValue = measured == RtLinkBits(0u) || measured == RtLinkBits(0xffffffffu);
        if (taps[i].weight > 0.0 && (measured != links || (!commonValue && any(notEqual(group, base)))))
            identical = false;
    }
    if (identical) return;

    // A probe can contribute from a neighbouring tap only if the short native
    // segment to this fragment is unoccluded. Two segments with a clear joint
    // cannot carry light from inside a sealed box to its exterior.
    ivec3 home = cameraCell + ivec3(floor(point));
    bool homeOpen = !forceCheck && rtDirectTap(point, home, cameraCell);
    for (int i = 0; i < 4; ++i) {
        if (taps[i].weight <= 0.0) continue;
        // A clear world-space chain protects the same sealed-room property.
        // If the chain fails, the original short segment can still be clear.
        bool connected = homeOpen && rtProbeCachedCorner(home, cells[i], a, b);
        if (!connected && !rtDirectTap(point, cells[i], cameraCell)) taps[i].weight = 0.0;
    }
}

RtWeighted rtInterpolatedLink(RtSurfaceTap taps[4], ivec3 key) {
    RtChannels contribution = RtChannels(0.0);
    float total = 0.0;
    for (int i = 0; i < 4; ++i) {
        if (taps[i].weight <= 0.0) continue;
        ivec3 entry = key - taps[i].base;
        if (any(lessThan(entry, ivec3(0))) || any(greaterThan(entry, ivec3(1)))) continue;
        uint bit = uint(entry.x + 2 * entry.y + 4 * entry.z);
        RtChannels value = RtChannels((taps[i].links >> (4u * bit)) & 15u) / 15.0;
        contribution += taps[i].weight * value;
        total += taps[i].weight;
    }
    return RtWeighted(contribution / max(total, 0.00001), total);
}

float rtGiCoverage(vec3 relative, ivec3 cameraCell) {
    ivec3 first = (rtProbeBase(cameraCell) - rtProbeCount / 2) * 4 + 2;
    vec3 grid = vec3(cameraCell - first) + relative;
    vec3 border = min(grid, vec3(rtExtent) - grid);
    return smoothstep(0.0, 2.0, min(border.x, min(border.y, border.z)));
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
    float coverage = rtGiCoverage(relative, cameraCell);
    if (coverage <= 0.0) RT_GI_EMPTY;

    ivec3 base = rtProbeBase(cell);
    if (!rtSameLinkGroup(base)) RT_GI_EMPTY;
    RtLinkBits links = rtSurfaceLinkWords(rtProbeLinkIndex(cell));
    ivec3 nativeCell = cell - lpvOrigin(cameraPosition);
    bool traceFromSurface = false;
    if (lpvVoxel(nativeCell) != 0u && !lpvFullCubeGeometry(nativeCell)) {
        vec3 toCentre = 0.5 - fract(relative);
        float d = length(toCentre);
        RtHit hit;
        traceFromSurface = d > 0.002
            && rtSceneHit(relative, toCentre / max(d, 0.002), d - 0.001, true, hit) != RT_CLEAR;
    }
    RtSurfaceTap taps[4];
    bool identical;
    rtGatherSurfaceTaps(relative, cameraCell, receiverNormal, base, links, traceFromSurface, taps, identical);
    if (links == RtLinkBits(0u) && identical) RT_GI_EMPTY;
    vec3 f = (vec3(cameraCell - (base * 4 + 2)) + relative) * 0.25;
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
            RtWeighted filtered = rtInterpolatedLink(taps, key);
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
        vec3 weights = mix(1.0 - f, f, vec3(corner));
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
