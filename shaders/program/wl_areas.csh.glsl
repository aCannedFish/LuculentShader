// Build a shading list of native rectangular emitters. The native light
// table, individual blocker ownership and per-block influence masks remain
// available to the ray tracer. Each invocation owns one eight-block tile.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_lights.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1024, 1, 1);

// Only a single exposed unit face can participate. The captured bounds
// distinguish a floor, ceiling and wall without a block or material list.
int wlAreaAxis(uvec3 bounds) {
    for (int axis = 0; axis < 3; ++axis) {
        uint plane = bounds[axis];
        if ((plane == 1u || plane == 65536u) && bounds[(axis + 1) % 3] == 65537u
            && bounds[(axis + 2) % 3] == 65537u) return axis;
    }
    return -1;
}

// Partition an occupied 4x4 patch into disjoint rectangles in fixed row
// order. Every member sees the same decomposition, even across hash changes.
bool wlAreaRepresentative(uint index, uvec4 light, out uint descriptor) {
    descriptor = 0u;
    if (light.y != 15u) return true;
    uvec3 bounds = uvec3(wlSourceBounds[index], wlSourceBoundsZ[index]);
    int axis = wlAreaAxis(bounds);
    if (axis < 0) return true;
    int a = (axis + 1) % 3;
    int b = (axis + 2) % 3;
    ivec3 cell = wlPosition(light.x, ivec3(floor(cameraPosition)));
    cell.y = wlSourceHeight[index];
    ivec2 local = ivec2(cell[a], cell[b]) & 3;
    ivec3 first = cell;
    first[a] -= local.x;
    first[b] -= local.y;
    uint own = 1u << uint(local.x + 4 * local.y);
    uint remaining = own;
    for (int p = 0; p < 16; ++p) {
        ivec3 probe = first;
        probe[a] += p & 3;
        probe[b] += p >> 2;
        uint slot = wlFindSource(wlKey(probe));
        if (slot >= wlSourceCount || wlSourceHeight[slot] != probe.y) continue;
        if (wlSources[slot].y == light.y && ((wlSources[slot].z ^ light.z) & 0xffffffu) == 0u
            && all(equal(uvec3(wlSourceBounds[slot], wlSourceBoundsZ[slot]), bounds)))
            remaining |= 1u << uint(p);
    }
    while (remaining != 0u) {
        int start = findLSB(remaining);
        int width = 1;
        while ((start & 3) + width < 4 && (remaining & (1u << uint(start + width))) != 0u) ++width;
        uint row = ((1u << uint(width)) - 1u) << uint(start);
        uint rectangle = row;
        int height = 1;
        while ((start >> 2) + height < 4) {
            row <<= 4u;
            if ((row & remaining) != row) break;
            rectangle |= row;
            ++height;
        }
        if ((rectangle & own) != 0u) {
            int anchor = start + (width - 1) / 2 + 4 * ((height - 1) / 2);
            // Even a 1x1 remnant is one-sided. Mark it explicitly because
            // a unit face pointing along negative X has all size/axis bits zero.
            descriptor = wlFieldSourceBit | (uint(width - 1) << 19u) | (uint(height - 1) << 21u)
                       | (uint(axis) << 23u) | (uint(bounds[axis] == 65536u) << 25u);
            return (1u << uint(anchor)) == own;
        }
        remaining &= ~rectangle;
    }
    return true;
}

void main() {
#if ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0
    uint i = gl_GlobalInvocationID.x;
    if (i >= wlCounts[1] || wlCounts[7] != 0u) return;
    uint tile = wlSourceTileList[i];
    // Only locally dense full faces use the angular field. Small lights
    // and ordinary interiors do not acquire a new per-pixel shading loop.
    int faces = 0;
    for (uint link = wlSourceTiles[tile].y; link != 0u && faces < 8;) {
        uint slot = link - 1u;
        if (wlSources[slot].y == 15u &&
            wlAreaAxis(uvec3(wlSourceBounds[slot], wlSourceBoundsZ[slot])) >= 0) ++faces;
        link = wlSources[slot].w;
    }
    bool dense = faces >= 8;
    // Keep the representation in the shape signature even for isolated
    // faces. A frame with incomplete registration uses ordinary lists.
    if (dense) wlSourceHash[tile].x += wlHash(wlFieldSourceBit);
    uint head = 0u;
    uint last = 0u;
    for (uint link = wlSourceTiles[tile].y; link != 0u;) {
        uint slot = link - 1u;
        uvec4 light = wlSources[slot];
        link = light.w;
        uint descriptor = 0u;
        if (dense && !wlAreaRepresentative(slot, light, descriptor)) continue;
        // The same one-sided test applies to sparse and lower-level
        // lamps. They still keep separate RGB, attenuation and highlights.
        if (descriptor == 0u) {
            uvec3 bounds = uvec3(wlSourceBounds[slot], wlSourceBoundsZ[slot]);
            int axis = wlAreaAxis(bounds);
            if (axis >= 0) {
                descriptor = wlFaceSourceBit | (uint(axis) << 23u)
                           | (uint(bounds[axis] == 65536u) << 25u);
            }
        }
        if (descriptor != 0u) {
            // Colour changes can split or join rectangles. Invalidate old
            // visibility whenever the set of patches actually changes.
            wlSourceHash[tile].x += wlHash(light.x ^ wlHash(descriptor));
        }
        wlSources[slot].w = descriptor;
        if (last == 0u) head = slot + 1u;
        else wlSources[last - 1u].w |= slot + 1u;
        last = slot + 1u;
    }
    // Spaced single faces also use the field, even if no pair can merge.
    wlSourceTiles[tile].y = head | (dense ? wlAreaTileBit : 0u);
#endif
}
