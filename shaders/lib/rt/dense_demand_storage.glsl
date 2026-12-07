#ifndef LUCULENT_DENSE_DEMAND_STORAGE
#define LUCULENT_DENSE_DEMAND_STORAGE

const uint wlDenseCapacity = 4096u;
const uint wlDenseMinimumSources = 2048u;
const uint wlDenseOpaqueComplete = 2u;
const uint wlDenseOpticalComplete = 16u;
layout(std430, binding = 11) buffer DenseDemand {
    uvec4 wlDenseState; // frame, enabled, queued groups, pending work
    uvec2 wlDenseOptics; // opaque flags and optical flags
    uvec4 wlDensePending[4096]; // original octant bucket, removed bits, frame
    uint wlDenseProbeFrame[2048];
    uint wlDemandReceiverFrame[1048576];
};

bool wlDenseActive() {
    return wlDenseState.x == uint(frameCounter) + 1u && wlDenseState.y == 1u;
}
#endif
