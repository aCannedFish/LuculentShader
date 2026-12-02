// Register the cells on both sides of compact terrain faces for tangent interpolation.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_faces.glsl"
#include "/lib/rt/world_geometry.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(8192, 1, 1);

// Publish the exterior interpolation footprint for both sides of every
// captured plane. The face mask itself belongs to the positive-side cell.
void main() {
    uint index = gl_GlobalInvocationID.x;
    if (index >= wlCounts[10])
        return;
    uint slot = wlFaceList[index];
    ivec3 origin = wlPosition(wlReceiverKeys[slot], ivec3(floor(cameraPosition)));
    origin.y = wlReceiverHeight[slot];
    uint masks = wlFaceMasks[slot] & 4095u;
    // A canonical cell owns all its positive-side planes. Sign their exact
    // completed masks once, independent of triangle order and duplicate faces.
    uint previousBank = 1u - (uint(frameCounter) & 1u);
    uint tile = wlFindLit(origin >> 3, previousBank);
    if (tile < wlTileCount) {
        atomicAdd(wlGeometryHash[tile], wlHash(wlReceiverKeys[slot] ^ wlHash(masks)));
    }
    // The face and its geometry signature remain available for shadow rays.
    vec3 relative = vec3(origin - ivec3(floor(cameraPosition))) + 0.5 - fract(cameraPosition);
    bool mayShade = wlMayShade(relative, vec3(0.5));
    if (ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0)
        mayShade = mayShade && wlKeepWorldLighting(relative, -2.5);
    for (int axis = 0; axis < 3; ++axis) {
        if (((masks >> uint(4 * axis)) & 15u) == 0u)
            continue;
        // Mark both bins which can approach a boundary plane. Interior
        // planes occur once, at offset one inside a two-block bin.
        ivec3 bin = origin >> 1;
        int offset = origin[axis] & 1;
        if (tile < wlTileCount)
            atomicOr(wlBinHeads[wlBinAddress(tile, bin)], wlBinPlane(axis, offset));
        if (offset == 0) {
            ivec3 adjacent = bin;
            adjacent[axis]--;
            uint other = (origin[axis] & 7) == 0 ? wlFindLit(adjacent >> 2, previousBank) : tile;
            if (other < wlTileCount)
                atomicOr(wlBinHeads[wlBinAddress(other, adjacent)], wlBinPlane(axis, 2));
        }
        if (!mayShade) continue;
        for (int j = 0; j < 18; ++j) {
            ivec3 cell = origin;
            cell[axis] -= j / 9;
            cell[(axis + 1) % 3] += j % 3 - 1;
            cell[(axis + 2) % 3] += (j / 3) % 3 - 1;
            wlAddReceiver(cell);
        }
    }
}
