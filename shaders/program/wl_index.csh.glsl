// Index the captured non-unit triangles in the bins traversed by local-light rays.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_geometry.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(8192, 1, 1);

#include "/lib/rt/world_faces.glsl"

void main() {
    uint id = gl_GlobalInvocationID.x;
    if (id >= min(wlCounts[4], wlTriangleLimit))
        return;
    RtTriangle tri = wlTriangles[id];
    vec3 b = tri.a + tri.ab, c = tri.a + tri.ac;
    vec3 lo = min(tri.a, min(b, c)), hi = max(tri.a, max(b, c));
    ivec3 camera = ivec3(floor(cameraPosition));
    vec3 mid = (lo + hi) * 0.5;
    ivec3 first = (camera + ivec3(floor(min(mid, lo + 0.00001)))) >> 1;
    ivec3 last = (camera + ivec3(floor(max(mid, hi - 0.00001)))) >> 1;
    uint bank = 1u - (uint(frameCounter) & 1u);
    for (int z = first.z; z <= last.z; ++z) {
        for (int y = first.y; y <= last.y; ++y) {
            for (int x = first.x; x <= last.x; ++x) {
                ivec3 bin = ivec3(x, y, z);
                uint tile = wlFindLit(bin >> 2, bank);
                if (tile >= wlTileCount || !wlSupportsBin(tile, bank, bin))
                    continue;
                uint addr = wlBinAddress(tile, bin);
                uint node = atomicAdd(wlCounts[5], 1u);
                if (node >= wlBinLinkLimit) {
                    wlInvalidateBins(tile, bank, wlBinBox(bin & 3, bin & 3));
                    atomicOr(wlCounts[7], 16u);
                } else
                    wlBinLinks[node] = uvec2(atomicExchange(wlBinHeads[addr], node + 1u), id);
            }
        }
    }
    uint requests = (tri.flags & 1u) != 0u ? wlEarlyReceiverBit
        : ((tri.flags & 18u) != 0u ? wlForwardReceiverBit : 0u);
    wlAddSurfaceReceivers(lo, hi, requests);
}
