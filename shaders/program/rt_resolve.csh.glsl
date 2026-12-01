#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/probes.glsl"
layout(rgba16f) uniform writeonly image3D rtResolvedImage;
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(8, 4, 48);

// Resolve the visibility-weighted probe query once per two-block sample. This
// keeps the geometry, cloud and water shaders independent of probe traversal.
void main() {
    ivec3 pixel = ivec3(gl_GlobalInvocationID);
    int face = pixel.z / 32;
    ivec3 cell = ivec3(pixel.xy, pixel.z % 32);
    vec3 world = floor(cameraPosition * 0.5) * 2.0 + vec3(cell * 2 - ivec3(32, 16, 32)) + 1.0;
    vec3 normal = vec3(0.0);
    normal[face / 2] = (face & 1) != 0 ? -1.0 : 1.0;
    vec3 energy = vec3(0.0);
#if GI_QUALITY > 0
    energy = rtIndirect(world, normal);
#endif
    imageStore(rtResolvedImage, pixel, vec4(energy, 1.0));
}
