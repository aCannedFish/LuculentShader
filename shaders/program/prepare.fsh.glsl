// Publish current-frame light candidates to the material and transmission passes.
/* RENDERTARGETS: 8,10 */
#include "/lib/lighting/local_volume.glsl"

layout(location=0) out vec4 result;
layout(location=1) out vec4 candidates;

#include "/lib/rt/lights.glsl"

void main() {
    result = vec4(0.0);
    candidates = vec4(0.0);
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    int address = pixel.x + pixel.y * textureSize(colortex8, 0).x;
    if (address < LPV_HEADER_SIZE) {
        if (address == 0) {
            result = vec4(lpvShape().x, frameCounter % 1024, frameCounter / 1024, 1961.0);
            candidates = result;
        } else {
            // World coordinates live only in the full-float candidate texture.
            // Half-float C8 would round integers beyond 2048 and overflow later.
            candidates = vec4(lpvOrigin(cameraPosition), 1.0);
        }
        return;
    }
    int index = address - LPV_HEADER_SIZE;
    ivec3 shape = lpvShape();
    if (index >= shape.x * shape.y * shape.z) return;
    ivec3 cell = lpvCell(index);
    uint voxel = lpvVoxel(cell);
    uint kind = lpvKind(voxel);
    result.a = float(kind);
    candidates = vec4(vec3(rtTileCandidates[rtTileIndex(cell / 4)].xyz + 1), 1.0);
#endif
}
