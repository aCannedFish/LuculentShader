#ifndef LUCULENT_RT_PROBES
#define LUCULENT_RT_PROBES
// Scrolling, world-aligned probes. The exact world key protects reused ring
// slots at negative coordinates and across camera teleports.
const ivec3 rtProbeCount = ivec3(16, 8, 16);
#if SIMPLE_DIMENSION == -1
// Bit 4 of the adjacency word certifies zero RGB at every interpolation
// corner. The three connection bits and the chromatic flag remain separate.
const uint rtDarkProbeGroup = 16u;
#endif
// Keep the native ray loop shared when a driver specialises small constant loops.
uniform int rtInterpolationCorners;
struct RtProbe {
    ivec4 key;
    vec4 energy[6];
    vec4 moments[3];
};
layout(std430, binding = 1) buffer RtIrradiance {
    RtProbe rtProbes[2048];
    // The 64 cells in a workgroup share geometry, probe endpoints and age.
    // Only their visibility samples differ. Keep the world key exact on reuse.
    ivec4 rtLinkGroups[2048];
    uint rtLinkSignatures[2048];
    uint rtProbeLinks[131072];
    // Positive-axis native connections to the next world cell. These three
    // bits share the geometry epoch of the probe links for the owning cell.
    uint rtProbeAdjacent[131072];
    // Only chromatic cells read these two extra nibble fields. The first
    // channel and all previous published offsets keep their original layout.
    uvec2 rtProbeGreenBlue[131072];
    // X selects chromatic terrain transport. Y records native snowfall so the
    // glass composite can skip sampling the foreground snow layer in rain.
    uvec4 rtTransportFrame[1];
};

uvec3 rtReadProbeLinks(int cell) {
    uint red = rtProbeLinks[cell];
    if ((rtProbeAdjacent[cell] & 8u) == 0u) return uvec3(red);
    return uvec3(red, rtProbeGreenBlue[cell]);
}

int rtProbeIndex(ivec3 key) {
    ivec3 p = key & (rtProbeCount - 1);
    return p.x + rtProbeCount.x * (p.y + rtProbeCount.y * p.z);
}

// Virtual interpolation knots lie on block boundaries. A receiver anywhere in
// one air cell therefore uses the same eight probes and connectivity mask.
ivec3 rtProbeBase(ivec3 cell) {
    return (cell - 2) >> 2;
}

ivec3 rtProbeCorner(int index) {
    return ivec3(index & 1, (index >> 1) & 1, index >> 2);
}

int rtProbeLinkIndex(ivec3 cell) {
    ivec3 p = cell & ivec3(63, 31, 63);
    return p.x + 64 * (p.y + 32 * p.z);
}

bool rtProbeValid(ivec3 key, int index) {
    ivec4 stamp = rtProbes[index].key;
    return all(equal(stamp.xyz, key)) && stamp.w > 0
        && frameCounter >= stamp.w && frameCounter - stamp.w <= 32;
}

// Subtract the integer camera origin before converting to float, keeping the
// local half-block position and relocation precise far from the world origin.
vec3 rtProbeRelative(ivec3 key, int index, ivec3 cameraCell) {
    vec3 relocation = vec3(rtProbes[index].energy[0].w, rtProbes[index].energy[1].w,
                           rtProbes[index].energy[2].w);
    return vec3(key * 4 - cameraCell) + 2.5 + relocation;
}
#endif
