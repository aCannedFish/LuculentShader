#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/scene.glsl"
#include "/lib/rt/lights.glsl"
#include "/lib/rt/probes.glsl"
#define RT_SHALLOW_FLOOR_WRITE
#include "/lib/water/shallow_floor_storage.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(128, 1, 1);

// Only heads and counters need resetting. Detached nodes and triangles are
// unreachable until a new shadow draw publishes them in this frame.
void main() {
    int index = int(gl_GlobalInvocationID.x);
    for (int cell = index; cell < 131072; cell += rtBinCount) {
        rtNativeCells[cell] = 0u;
        rtEmissionTints[cell] = 0u;
    }
    if (index < 2048) {
        rtSceneHash[index] = 0u;
#if GI_QUALITY > 0
        rtActorLow[index] = ivec4(2147483647, 2147483647, 2147483647, 0);
        rtActorHigh[index] = ivec4(-2147483647, -2147483647, -2147483647, 0);
#endif
    }
    if (index < 256) rtMacro[index] = 0u;
    rtHeads[index] = 0u;
    rtBinState[index] = 0u;
    if (index == 0) {
#if SIMPLE_DIMENSION == 0 && ENABLE_TAA == 1 && DEBUG_VIEW == 0
        if (all(greaterThan(imageSize(rtShallowBed), ivec2(0))))
            imageStore(rtShallowBed, ivec2(0), vec4(0.0));
#endif
        rtTriangleCount = 0u;
        rtLinkCount = 0u;
        rtOverflow = 0u;
        rtTransportFrame[0].x = 0u;
        rtNativePeak = 0u;
        rtMaterialPeak = 0u;
        rtLitVertices = 0u;
        rtActiveTileCount = 0u;
        rtPlayerTextureCount = 0u;
        rtPlayerLow = ivec4(2147483647, 2147483647, 2147483647, 0);
        rtPlayerHigh = ivec4(-2147483647, -2147483647, -2147483647, 0);
        rtFrame = uint(frameCounter) + 1u;
    }
}
