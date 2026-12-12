#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/scene.glsl"
#include "/lib/rt/lights.glsl"
#include "/lib/rt/probes.glsl"
#include "/lib/rt/dirty.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(768, 1, 1);

// Actor silhouettes can cover only a fraction of one angular sample. Select
// nearby probes from the actual submitted geometry in stable world coordinates.
void rtMarkActorProbes(vec3 low, vec3 high, ivec3 cameraCell, uint geometrySignature) {
    const float radius = 5.0;
    ivec3 centreKey = cameraCell >> 2;
    vec3 fraction = vec3(cameraCell & 3);
    ivec3 first = max(ivec3(ceil((low + fraction - radius - 2.5) * 0.25)), -rtProbeCount / 2);
    ivec3 last = min(ivec3(floor((high + fraction + radius - 2.5) * 0.25)), rtProbeCount / 2 - 1);
    for (int z = first.z; z <= last.z; ++z) {
        for (int y = first.y; y <= last.y; ++y) {
            for (int x = first.x; x <= last.x; ++x) {
                ivec3 offset = ivec3(x, y, z);
                vec3 probe = vec3(4 * offset) - fraction + 2.5;
                vec3 gap = max(max(low - probe, probe - high), vec3(0.0));
                float support = 1.0 - smoothstep(4.0, radius * radius, dot(gap, gap));
                uint code = uint(round(255.0 * support));
                if (code == 0u) continue;
                int slot = rtProbeIndex(centreKey + offset);
                ivec3 firstCorner = ivec3(floor((low - probe) * 64.0));
                ivec3 lastCorner = ivec3(ceil((high - probe) * 64.0));
                for (int axis = 0; axis < 3; ++axis) {
                    atomicMin(rtActorLow[slot][axis], firstCorner[axis]);
                    atomicMax(rtActorHigh[slot][axis], lastCorner[axis]);
                }
                // Diagonally adjacent tiles can affect this angular aperture
                // as well. Include actual material/shape changes in its key.
                atomicAdd(rtActorLow[slot].w, int(geometrySignature));
                atomicMax(rtActorHigh[slot].w, int(code));
            }
        }
    }
}

// Mark the unit-cell interiors touched by a triangle's conservative bounds.
// A face on an integer block boundary does not occupy either inset interior.
uint rtCellInteriorMask(vec3 low, vec3 high, ivec3 bin) {
    vec3 lower = vec3(bin * 2 - rtExtent / 2);
    vec3 middle = lower + 1.0;
    bvec3 firstLow = lessThanEqual(low, middle - rtCellInteriorMargin);
    bvec3 firstHigh = greaterThanEqual(high, lower + rtCellInteriorMargin);
    bvec3 lastLow = lessThanEqual(low, middle + 1.0 - rtCellInteriorMargin);
    bvec3 lastHigh = greaterThanEqual(high, middle + rtCellInteriorMargin);
    uint x = (firstLow.x && firstHigh.x ? 0x55u : 0u) | (lastLow.x && lastHigh.x ? 0xaau : 0u);
    uint y = (firstLow.y && firstHigh.y ? 0x33u : 0u) | (lastLow.y && lastHigh.y ? 0xccu : 0u);
    uint z = (firstLow.z && firstHigh.z ? 0x0fu : 0u) | (lastLow.z && lastHigh.z ? 0xf0u : 0u);
    return (x & y & z) << 1u;
}

// Build lists in compute, once per captured triangle. Native geometry draws
// only publish surface records. Reflections, shadows and GI share this index.
void main() {
    uint id = gl_GlobalInvocationID.x;
    if (id >= min(rtTriangleCount, rtTriangleLimit)) return;
    RtTriangle tri = rtTriangles[id];
    if ((tri.flags & 2u) != 0u)
        atomicExchange(rtTransportFrame[0].x, uint(frameCounter) + 1u);
    ivec3 cameraBlock = ivec3(floor(cameraPosition));
    ivec3 tile = (cameraBlock + ivec3(floor(tri.a + (tri.ab + tri.ac) / 3.0))) >> 2;
    ivec3 fixedVertex = cameraBlock * 32 + ivec3(round(tri.a * 32.0));
    uint signature = rtPositionHash(fixedVertex) ^ rtPositionHash(ivec3(round(tri.ab * 32.0)))
        ^ rtMixBits(rtPositionHash(ivec3(round(tri.ac * 32.0)))) ^ tri.uvA ^ tri.lighting;
    // Probe links follow the same two-sided native alpha and glass tests as
    // secondary rays. A material or animated cutout can change at fixed vertices.
    // The upper bits point into transient per-draw skin storage.
    signature ^= rtMixBits(tri.uvB) ^ rtMixBits(tri.uvC + 1u) ^ rtMixBits(tri.flags & 65535u);
    if ((tri.flags & 1u) != 0u) signature ^= rtMixBits(tri.actorAlpha);
    if ((tri.flags & 2u) != 0u) signature ^= rtMixBits(tri.tint);
    atomicAdd(rtSceneHash[rtRingTile(tile)], rtMixBits(signature));
    vec3 b = tri.a + tri.ab;
    vec3 c = tri.a + tri.ac;
    // Half-open bins avoid registering an entire cube face in both adjacent
    // bins. Axis ties are tested on both ends of the ray's crossing interval.
    vec3 lo = min(tri.a, min(b, c));
    vec3 hi = max(tri.a, max(b, c));
    // Include limbs, equipment and animation before any optical pass.
    // Quantize outwards so a grazing ray cannot miss a thin sleeve.
    if ((tri.flags & rtPlayerBit) != 0u) {
        for (int axis = 0; axis < 3; ++axis) {
            atomicMin(rtPlayerLow[axis], int(floor(256.0 * lo[axis])));
            atomicMax(rtPlayerHigh[axis], int(ceil(256.0 * hi[axis])));
        }
        atomicAdd(rtPlayerLow.w, 1);
    }
#if GI_QUALITY > 0
    if ((tri.flags & 1u) != 0u) rtMarkActorProbes(lo, hi, cameraBlock, rtMixBits(signature ^ tri.tint));
    // Include the small barycentric tolerance used by the triangle test.
    vec3 interiorPad = 0.0003 + 0.00004 * (abs(tri.ab) + abs(tri.ac));
#endif
    vec3 mid = 0.5 * (lo + hi);
    ivec3 first = max(rtBin(min(mid, lo + 0.00001)), ivec3(0));
    ivec3 last = min(rtBin(max(mid, hi - 0.00001)), rtGrid - 1);
    if (any(greaterThan(first, last))) return;
    ivec3 span = last - first + 1;
    uint count = uint(span.x * span.y * span.z);
    uint base = atomicAdd(rtLinkCount, count);
    for (uint i = 0u; i < count; ++i) {
        int offset = int(i);
        ivec3 cell = first + ivec3(offset % span.x, (offset / span.x) % span.y, offset / (span.x * span.y));
        int bin = rtBinIndex(cell);
        ivec3 macro = cell / 4;
        atomicOr(rtMacro[macro.x + 8 * (macro.y + 4 * macro.z)], 1u);
        uint link = base + i;
        uint state = 0u;
#if GI_QUALITY > 0
        state = rtCellInteriorMask(lo - interiorPad, hi + interiorPad, cell);
#endif
        if (link >= rtLinkLimit) {
            state |= rtBinOverflowBit;
            atomicOr(rtOverflow, 1u);
        } else {
            uint prev = atomicExchange(rtHeads[bin], link + 1u);
            rtLinks[link] = uvec2(prev, id);
#if GI_QUALITY > 0
            // Adding a multiple of 512 leaves the occupancy and overflow bits intact.
            atomicAdd(rtBinState[bin], 1u << rtBinLinkShift);
#endif
        }
        if (state != 0u) atomicOr(rtBinState[bin], state);
    }
}
