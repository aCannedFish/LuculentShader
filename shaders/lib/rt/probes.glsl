#ifndef LUCULENT_RT_PROBES
#define LUCULENT_RT_PROBES
// Scrolling, world-aligned probes. The exact world key protects reused ring
// slots at negative coordinates and across camera teleports.
const ivec3 rtProbeCount = ivec3(16, 8, 16);
struct RtProbe {
    ivec4 key;
    vec4 energy[6];
    vec4 moments[3];
};
layout(std430, binding = 1) buffer RtIrradiance {
    RtProbe rtProbes[];
};

int rtProbeIndex(ivec3 key) {
    ivec3 p = key & (rtProbeCount - 1);
    return p.x + rtProbeCount.x * (p.y + rtProbeCount.y * p.z);
}

// Each neighbour contributes irradiance in the receiver normal's hemisphere.
// Directional distance moments reject probes separated by a wall.
uniform int rtInterpolationCorners;
vec3 rtIndirect(vec3 world, vec3 normal) {
    vec3 coord = (world + normal * 0.08 - 2.5) * 0.25;
    ivec3 base = ivec3(floor(coord));
    vec3 f = fract(coord);
    vec3 sum = vec3(0.0);
    float total = 0.0;
    for (int i = 0; i < rtInterpolationCorners; ++i) {
        ivec3 corner = ivec3(i & 1, (i >> 1) & 1, i >> 2);
        ivec3 key = base + corner;
        int index = rtProbeIndex(key);
        ivec4 stamp = rtProbes[index].key;
        int age = frameCounter - stamp.w;
        if (any(notEqual(stamp.xyz, key)) || stamp.w <= 0 || age < 0 || age > 32) continue;
        vec3 relocation = vec3(rtProbes[index].energy[0].w, rtProbes[index].energy[1].w, rtProbes[index].energy[2].w);
        vec3 delta = world + normal * 0.08 - (vec3(key * 4) + 2.5 + relocation);
        float distance = max(length(delta), 0.001);
        vec3 toward = delta / distance;
        vec3 axisWeight = toward * toward;
        vec3 energy = vec3(0.0);
        vec2 moments = vec2(0.0);
        for (int axis = 0; axis < 3; ++axis) {
            int lobe = axis * 2 + int(normal[axis] < 0.0);
            energy += normal[axis] * normal[axis] * rtProbes[index].energy[lobe].rgb;
            vec4 pair = rtProbes[index].moments[axis];
            moments += axisWeight[axis] * (toward[axis] < 0.0 ? pair.zw : pair.xy);
        }
        float variance = max(0.01, moments.y - moments.x * moments.x);
        float beyond = max(distance - moments.x - 0.05, 0.0);
        float visibility = variance / (variance + beyond * beyond);
        vec3 trilinear = mix(1.0 - f, f, vec3(corner));
        float weight = trilinear.x * trilinear.y * trilinear.z
            * max(0.02, dot(-toward, normal)) * visibility * visibility * visibility;
        sum += energy * weight;
        total += weight;
    }
    return sum / max(total, 0.05);
}
#endif
