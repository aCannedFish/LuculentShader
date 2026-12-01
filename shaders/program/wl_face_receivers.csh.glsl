// Register the cells on both sides of compact terrain faces for tangent interpolation.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_faces.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(4096, 1, 1);

// Publish the exterior interpolation footprint for both sides of every
// captured plane. The face mask itself belongs to the positive-side cell.
void main() {
    uint index = gl_GlobalInvocationID.x;
    if (index >= wlCounts[10])
        return;
    uint slot = wlFaceList[index];
    ivec3 origin = wlPosition(wlReceiverKeys[slot], ivec3(floor(cameraPosition)));
    origin.y = wlReceiverHeight[slot];
    uint masks = wlFaceMasks[slot];
    // A canonical cell owns all its positive-side planes. Sign their exact
    // completed masks once, independent of triangle order and duplicate faces.
    uint previousBank = 1u - (uint(frameCounter) & 1u);
    uint tile = wlFindLit(origin >> 3, previousBank);
    if (tile < wlTileCount) {
        atomicAdd(wlGeometryHash[tile], wlHash(wlReceiverKeys[slot] ^ wlHash(masks)));
    }
    for (int axis = 0; axis < 3; ++axis) {
        if (((masks >> uint(4 * axis)) & 15u) == 0u)
            continue;
        for (int j = 0; j < 18; ++j) {
            ivec3 cell = origin;
            cell[axis] -= j / 9;
            cell[(axis + 1) % 3] += j % 3 - 1;
            cell[(axis + 2) % 3] += (j / 3) % 3 - 1;
            wlAddReceiver(cell);
        }
    }
}
