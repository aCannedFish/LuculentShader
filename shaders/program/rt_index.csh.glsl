#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/scene.glsl"
#include "/lib/rt/lights.glsl"
#include "/lib/rt/probes.glsl"
#include "/lib/rt/dirty.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(768, 1, 1);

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
    signature ^= rtMixBits(tri.uvB) ^ rtMixBits(tri.uvC + 1u) ^ rtMixBits(tri.flags);
    if ((tri.flags & 1u) != 0u) signature ^= rtMixBits(tri.actorAlpha);
    if ((tri.flags & 2u) != 0u) signature ^= rtMixBits(tri.tint);
    atomicAdd(rtSceneHash[rtRingTile(tile)], rtMixBits(signature));
    vec3 b = tri.a + tri.ab;
    vec3 c = tri.a + tri.ac;
    // Half-open bins avoid registering an entire cube face in both adjacent
    // bins. Axis ties are tested on both ends of the ray's crossing interval.
    vec3 lo = min(tri.a, min(b, c));
    vec3 hi = max(tri.a, max(b, c));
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
        if (link >= rtLinkLimit) {
            atomicOr(rtIncomplete[bin], 1u);
            atomicOr(rtOverflow, 1u);
        } else {
            uint prev = atomicExchange(rtHeads[bin], link + 1u);
            rtLinks[link] = uvec2(prev, id);
        }
    }
}
