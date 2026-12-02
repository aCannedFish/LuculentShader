#ifndef LUCULENT_RECEIVER_QUEUE
#define LUCULENT_RECEIVER_QUEUE

// A 4x4x4 octant uses 64 independent cell bits. One workgroup will shade
// nearby cells together so their light lists and visibility reads are coherent.
layout(std430, binding = 7) buffer VisibleLightReceivers {
    uvec2 wlShadeMasks[524288];
};

const uint wlEarlyReceiverBit = 1u << 24u;
const uint wlForwardReceiverBit = 1u << 25u;

int wlReceiverOctant(ivec3 cell) {
    ivec3 octant = (cell >> 2) & 1;
    return octant.x + 2 * octant.y + 4 * octant.z;
}

#endif
