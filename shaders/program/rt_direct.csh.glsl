#include "/lib/lighting/local_volume.glsl"
layout(rgba16f) uniform writeonly image3D rtDirectImage;
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(16, 8, 16);

// Resolve coloured diffuse irradiance once per voxel. Independent visibility
// stays per source, so red and blue lamps can illuminate opposite wall faces.
void main() {
    ivec3 cell = ivec3(gl_GlobalInvocationID);
    vec4 lobes[6];
    for (int face = 0; face < 6; ++face) lobes[face] = vec4(0.0);
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
    ivec4 ids = rtTileCandidates[rtTileIndex(cell / 4)];
    for (int i = 0; i < 3 && ids[i] >= 0; ++i) {
        ivec3 source = lpvCell(ids[i]);
        uint material = lpvVoxel(source);
        vec3 delta = vec3(source - cell) + vec3(0.0, 0.22, 0.0);
        float distance = length(delta);
        float energy = lpvSourceEnergy(distance, lpvEmission(material));
        if (energy <= 0.0) continue;
        vec3 direction = delta / max(0.001, distance);
        ivec2 address = lpvAddress(cell) + ivec2(0, i * textureSize(colortex8, 0).y);
        vec3 transmission = texelFetch(colortex11, address, 0).rgb;
        vec3 hue = lpvColour(material);
        vec3 flux = energy * hue * hue * transmission;
        for (int face = 0; face < 6; ++face) {
            float cosine = direction[face / 2] * ((face & 1) == 0 ? 1.0 : -1.0);
            lobes[face].rgb += flux * (0.35 + 0.65 * max(0.0, cosine));
            lobes[face].a = max(lobes[face].a, energy);
        }
    }
#endif
    for (int face = 0; face < 6; ++face)
        imageStore(rtDirectImage, cell + ivec3(0, 0, 64 * face), lobes[face]);
}
