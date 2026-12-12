#ifndef LUCULENT_RT_TRACE
#define LUCULENT_RT_TRACE
#include "/lib/rt/scene.glsl"
#include "/lib/rt/lights.glsl"
uniform sampler2D rtBlockAtlas;

// Uniform budgets keep large bounded terrain loops compact in the native driver.
uniform int rtRaySteps;
uniform int rtBinLimit;
const int RT_CLEAR = 0;
const int RT_HIT = 1;
const int RT_UNKNOWN = 2;
const int RT_INCOMPLETE = 3;
struct RtHit {
    uint triangle;
    vec2 atlasUv;
    float distance;
    vec3 normal;
    vec3 albedo;
    vec4 light;
    bool glass;
    int glassId;
};

// Test a two-sided native triangle. The geometric normal always faces the
// incoming ray. Cutout terrain uses the original UVs and active resource pack.
#ifdef RT_NEAR_WATER_ALPHA_OPENING
float rtWaterRejectedAlphaDistance;
#endif
bool rtIntersect(uint id, vec3 origin, vec3 ray, float low, bool lightRay, inout RtHit hit) {
    RtTriangle tri = rtTriangles[id];
#ifdef RT_WATER_EXIT_REFRACTION
    // Only the water-to-air transmission pass excludes local held items.
    // The player, shadows and the separate reflection pass stay intact.
    if (!lightRay && (tri.flags & rtHeldItemBit) != 0u) return false;
#endif
#ifdef RT_HAND_VISIBILITY
    // The held item is inside the player's draw. Only its own light
    // rays skip this mesh. Other sources still cast the player's shadow.
    if ((tri.flags & rtPlayerBit) != 0u) return false;
#endif
#ifdef RT_GI_SCALAR_ONLY
    const int glassId = 0;
#else
    int glassId = rtGlassMaterial(tri.flags);
    if (lightRay && rtClearLightGlass(glassId)) return false;
#endif
    vec3 p = cross(ray, tri.ac);
    float det = dot(tri.ab, p);
    if (abs(det) < 1e-7) return false;
    vec3 t = origin - tri.a;
    float u = dot(t, p) / det;
    if (u < -0.00001 || u > 1.00001) return false;
    vec3 q = cross(t, tri.ab);
    float v = dot(ray, q) / det;
    if (v < -0.00001 || u + v > 1.00001) return false;
    float distance = dot(tri.ac, q) / det;
    if (distance < low || distance >= hit.distance) return false;
    vec4 colour = unpackUnorm4x8(tri.tint);
    if (glassId != 0) {
        hit.atlasUv = vec2(0.0);
        colour = vec4(1.0); // Specular surface light is neutral; Beer carries the dye.
    } else if (!lightRay && (tri.flags >> 16u) != 0u) {
        vec2 a = unpackUnorm2x16(tri.uvA);
        vec2 b = unpackUnorm2x16(tri.uvB);
        vec2 c = unpackUnorm2x16(tri.uvC);
        vec2 lower = min(a, min(b, c));
        vec2 extent = max(a, max(b, c)) - lower;
        vec2 uv = a + (b - a) * u + (c - a) * v;
        vec2 tile = (uv - lower) / max(extent, vec2(1e-6));
        ivec2 texel = clamp(ivec2(tile * 8.0), ivec2(0), ivec2(7));
        uint base = ((tri.flags >> 16u) - 1u) * 64u;
        colour = unpackUnorm4x8(rtPlayerTexel[base + uint(texel.x + 8 * texel.y)]);
        if (colour.a < 0.1) return false;
    } else if ((tri.flags & 1u) != 0u) {
        ivec2 bit = clamp(ivec2(vec2(u, v) * 4.0), ivec2(0), ivec2(3));
        if ((tri.actorAlpha & (1u << uint(bit.x + 4 * bit.y))) == 0u) return false;
    } else {
        vec2 uv = unpackUnorm2x16(tri.uvA) * (1.0 - u - v)
            + unpackUnorm2x16(tri.uvB) * u + unpackUnorm2x16(tri.uvC) * v;
        vec4 texel = textureLod(rtBlockAtlas, uv, 0.0);
        colour *= texel;
        if (colour.a < 0.1) {
#ifdef RT_NEAR_WATER_ALPHA_OPENING
            if (!lightRay && texel.a < 0.1) rtWaterRejectedAlphaDistance = min(rtWaterRejectedAlphaDistance, distance);
#endif
            return false;
        }
        hit.atlasUv = uv;
    }
    hit.triangle = id;
    hit.distance = distance;
    hit.normal = normalize(cross(tri.ab, tri.ac)) * sign(det);
    hit.albedo = pow(max(colour.rgb, vec3(0.0)), vec3(2.2));
    hit.light = unpackUnorm4x8(tri.lighting);
    hit.glass = (tri.flags & 2u) != 0u;
    hit.glassId = glassId;
    return true;
}

// Convert a world-space ray footprint to atlas texels using the hit triangle's
// UV gradients. Native alpha and geometry remain those of the actual first hit.
void rtFilterMirrorTexel(inout RtHit hit, vec3 ray, float footprint) {
    RtTriangle tri = rtTriangles[hit.triangle];
    if (hit.glassId != 0 || (tri.flags & 1u) != 0u) return;
    vec2 atlas = vec2(textureSize(rtBlockAtlas, 0));
    vec2 a = unpackUnorm2x16(tri.uvA) * atlas;
    vec2 db = unpackUnorm2x16(tri.uvB) * atlas - a;
    vec2 dc = unpackUnorm2x16(tri.uvC) * atlas - a;
    float area = max(length(cross(tri.ab, tri.ac)), 0.000001);
    float density = max(length(tri.ac * db.x - tri.ab * dc.x),
        length(tri.ac * db.y - tri.ab * dc.y)) / area;
    vec2 span = max(max(db, dc), vec2(0.0)) - min(min(db, dc), vec2(0.0));
    float safeWidth = max(1.0, min(span.x, span.y) * 0.5);
    float width = footprint * density / max(abs(dot(ray, hit.normal)), 0.12);
    float lod = log2(clamp(width, 1.0, safeWidth));
    if (lod <= 0.01) return;
    vec4 sampleValue = textureLod(rtBlockAtlas, hit.atlasUv, lod);
    if (sampleValue.a > 0.1) {
        vec3 rgb = unpackUnorm4x8(tri.tint).rgb * sampleValue.rgb;
        hit.albedo = pow(max(rgb, vec3(0.0)), vec3(2.2));
    }
}

// Two-block DDA visits bins in increasing distance. An incomplete list or a
// ray leaving the capture box has a distinct result from a verified clear ray.
int rtSceneHit(vec3 origin, vec3 ray, float limit, bool lightRay, out RtHit hit) {
    hit.distance = limit;
    if (rtFrame != uint(frameCounter) + 1u) return RT_INCOMPLETE;
    if ((rtOverflow & 2u) != 0u) return RT_INCOMPLETE;
    ivec3 cell = rtBin(origin);
    ivec3 stepCell = ivec3(sign(ray));
    vec3 stride = 2.0 / max(abs(ray), vec3(1e-12));
    vec3 lower = vec3(cell * 2 - rtExtent / 2);
    vec3 edge = lower + step(vec3(0.0), ray) * 2.0;
    vec3 next = abs(edge - origin) * stride * 0.5;
    next = mix(vec3(1e20), next, notEqual(stepCell, ivec3(0)));
    float low = 0.001;
    for (int i = 0; i < rtRaySteps; ++i) {
        if (!rtInGrid(cell)) return RT_UNKNOWN;
        ivec3 macro = cell / 4;
        if (rtMacro[macro.x + 8 * (macro.y + 4 * macro.z)] == 0u) {
            ivec3 remainder = cell & 3;
            ivec3 cellsToEdge = mix(remainder, 3 - remainder, greaterThan(stepCell, ivec3(0)));
            vec3 macroEdge = next + vec3(cellsToEdge) * stride;
            float crossing = min(macroEdge.x, min(macroEdge.y, macroEdge.z));
            if (crossing >= limit) return RT_CLEAR;
            vec3 passed = floor(max(vec3(0.0), (vec3(crossing + 0.00001) - next) / stride + 1.0));
            cell += stepCell * ivec3(passed);
            next += stride * passed;
            low = max(0.001, crossing - 0.0001);
            continue;
        }
        int bin = rtBinIndex(cell);
        uint state = rtBinState[bin];
        int budget = rtBinLimit;
#ifdef RT_HAND_VISIBILITY
        bool nearPlayer = true;
#else
        bool nearPlayer = !lightRay;
#endif
        // Armour and both held items can fill one two-block bin. Extend
        // only local optical / hand rays, keeping GI and shadow budgets.
        if (nearPlayer && all(lessThanEqual(abs(cell - rtGrid / 2), ivec3(1)))) {
            budget *= 3;
        }
        if ((state & rtBinOverflowBit) != 0u) return RT_INCOMPLETE;
#if GI_QUALITY > 0
        // The old result is incomplete whenever more links remain than
        // its traversal budget allows, even if the prefix contains a hit.
        if ((state >> rtBinLinkShift) > uint(max(budget, 0))) return RT_INCOMPLETE;
#endif
        float crossing = min(next.x, min(next.y, next.z));
        hit.distance = min(crossing + 0.0001, limit);
        uint link = rtHeads[bin];
        bool found = false;
        for (int n = 0; link != 0u && n < budget; ++n) {
            uvec2 node = rtLinks[link - 1u];
            if (rtIntersect(node.y, origin, ray, low, lightRay, hit)) found = true;
            link = node.x;
        }
        if (link != 0u) return RT_INCOMPLETE;
        if (found) return RT_HIT;
        if (crossing >= limit) return RT_CLEAR;
        bvec3 advance = lessThanEqual(next, vec3(crossing + 0.000001));
        cell += stepCell * ivec3(advance);
        next += stride * vec3(advance);
        low = max(0.001, crossing - 0.0001);
    }
    return RT_INCOMPLETE;
}

// Follow transparent intersections on the same ray until the light, an opaque
// surface, or a known cache limit is reached. tint is applied per interface.
int rtFirstHit(vec3 origin, vec3 ray, float limit, out RtHit hit) {
    return rtSceneHit(origin, ray, limit, false, hit);
}

// Probe directions collect diffuse bounce at the first real receiver behind
// dielectrics. A light-blocking tinted block terminates transport at its face.
int rtProbeTransportHit(vec3 start, vec3 ray, float limit, out RtHit hit, out vec3 transfer) {
    transfer = vec3(1.0);
    float travelled = 0.0;
    for (int layer = 0; layer < 8; ++layer) {
        int state = rtSceneHit(start + ray * travelled, ray, limit - travelled, true, hit);
        if (state != RT_HIT) return state;
        travelled += hit.distance;
        if (hit.glassId == 0 || glassBlocksLight(hit.glassId)) {
            if (glassBlocksLight(hit.glassId)) transfer = vec3(0.0);
            hit.distance = travelled;
            return RT_HIT;
        }
        transfer *= rtGlassTransfer(hit.glassId, dot(ray, hit.normal));
        travelled += 0.002;
        if (travelled >= limit) return RT_CLEAR;
    }
    return RT_INCOMPLETE;
}

// Transmission is independent of the material's reflection colour.
vec3 rtInterfaceTransfer(RtHit hit, vec3 ray) {
    if (hit.glassId != 0) return rtGlassTransfer(hit.glassId, dot(ray, hit.normal));
    return mix(vec3(1.0), sqrt(hit.albedo), 0.65);
}

vec3 rtVisibility(vec3 origin, vec3 direction, float distance) {
#ifdef RT_GI_SCALAR_ONLY
    // The dispatch guard already certifies there are no optical glass faces.
    if (distance <= 0.002) return vec3(1.0);
    RtHit unused;
    return rtSceneHit(origin, direction, distance, false, unused) == RT_CLEAR ? vec3(1.0) : vec3(0.0);
#else
    vec3 throughput = vec3(1.0);
    for (int layer = 0; layer < 8; ++layer) {
        if (distance <= 0.002) return throughput;
        RtHit hit;
        int state = rtSceneHit(origin, direction, distance, true, hit);
        if (state == RT_CLEAR) return throughput;
        if (state != RT_HIT || !hit.glass || glassBlocksLight(hit.glassId)) return vec3(0.0);
        throughput *= rtInterfaceTransfer(hit, direction);
        float travel = hit.distance + 0.002;
        origin += direction * travel;
        distance -= travel;
    }
    return vec3(0.0);
#endif
}
#endif
