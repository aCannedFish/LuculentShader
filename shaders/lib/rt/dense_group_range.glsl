// Preserve the existing source group's conservative receiver-bin support.
// The native group node still owns its ordering, tile key and octant bits.
layout(std430, binding = 3) restrict buffer WlDenseGroupRange {
    uvec2 wlDenseGroupSupport[];
};

const uint wlDenseGroupMinimumSources = 2048u;
