// Hash nearby light and blocker records for reuse of the previous frame's visibility.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_lights.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1024, 1, 1);

// Reuse direct lighting only while every source and possible blocker on its
// short visibility paths still belongs to the same world-space neighbourhood.
void main() {
    uint bank = uint(frameCounter) & 1u;
    uint i = gl_GlobalInvocationID.x;
    if (i >= wlCounts[2u + bank])
        return;
    uint slot = wlLitList[bank * wlTileCount + i];
    uint tileKey = wlLitKeys[bank * wlTileCount + slot];
    ivec3 tile = wlPosition(tileKey, ivec3(floor(cameraPosition)) >> 3);
    uint geometry = 0u;
    uint sources = 0u;
    for (int j = 0; j < 125; ++j) {
        ivec3 neighbour = tile + ivec3(j % 5, (j / 5) % 5, j / 25) - 2;
        uint geo = wlFindLit(neighbour, 1u - bank);
        if (geo < wlTileCount) {
            geometry +=
                wlHash(wlGeometryHash[geo] ^ wlKey(neighbour) ^ (wlMissingGeometry[geo] * 0x51ba3457u));
        }
        uint lights = wlFindSourceTile(neighbour);
        if (lights < wlTileCount)
            sources += wlSourceHash[lights];
    }
    wlTileSignature[slot] = uvec2(geometry, sources);
}
