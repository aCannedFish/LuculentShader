// After support expansion, the low 19 bits still hold the next physical
// source link. The upper bits describe the rectangle centred on this block.
const uint wlLightLinkMask = 0x7ffffu;
const uint wlAreaTileBit = 0x80000000u;
const uint wlAreaGroupBit = 8u;
const uint wlFieldSourceBit = 1u << 26u;
// Bits 23..24 carry the normal axis, 25 its sign. Bit 27 marks
// single-sided emitters that retain the ordinary point-light response.
const uint wlFaceSourceBit = 1u << 27u;

bool wlAreaLight(uvec4 light) {
    return (light.w & wlFieldSourceBit) != 0u;
}

// The representative is the lower of the two central blocks on an even
// axis, so its actual centre remains within the original unit cube.
vec3 wlAreaCentre(uint descriptor, out vec3 extent) {
    int axis = int((descriptor >> 4u) & 3u);
    ivec3 size = ivec3(0);
    size[(axis + 1) % 3] = 1 + int(descriptor & 3u);
    size[(axis + 2) % 3] = 1 + int((descriptor >> 2u) & 3u);
    vec3 centre = vec3(1.0) - 0.5 * vec3(size & 1);
    centre[axis] = float((descriptor >> 6u) & 1u);
    extent = vec3(size);
    return centre;
}
