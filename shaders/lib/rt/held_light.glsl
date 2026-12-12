#ifndef LUCULENT_HELD_LIGHT
#define LUCULENT_HELD_LIGHT
// Read the live inventory supplied by Iris. Player-relative coordinates
// also work when the third-person camera is on the opposite side of a wall.
uniform int heldItemId;
uniform int heldItemId2;
uniform int heldBlockLightValue;
uniform int heldBlockLightValue2;
uniform vec3 relativeEyePosition;
uniform vec3 playerLookVector;

int rtHandLevel(int hand) {
    int item = hand == 0 ? heldItemId : heldItemId2;
    if (item == 707) return 15;
    return clamp(hand == 0 ? heldBlockLightValue : heldBlockLightValue2, 0, 15);
}

vec3 rtHandTint(int hand) {
    int item = hand == 0 ? heldItemId : heldItemId2;
    if (item == 701) return vec3(0.18, 0.82, 1.0);
    if (item == 702) return vec3(1.0, 0.035, 0.012);
    if (item == 703) return vec3(0.68, 1.0, 0.92);
    if (item == 704) return vec3(0.24, 1.0, 0.54);
    if (item == 705) return vec3(0.56, 1.0, 0.47);
    if (item == 706) return vec3(1.0, 0.61, 0.83);
    if (item == 707) return vec3(1.0, 0.30, 0.045);
    return vec3(1.0, 0.62, 0.26);
}

// A stable grip offset avoids attaching the light to bobbing screen-space
// hand geometry. Vertical look angles use the camera's horizontal basis.
vec3 rtHandOrigin(int hand) {
    vec3 forward = playerLookVector;
    if (dot(forward,forward) < 0.5) forward = -gbufferModelViewInverse[2].xyz;
    vec3 side = cross(forward, vec3(0.0, 1.0, 0.0));
    side = dot(side, side) > 0.0001 ? normalize(side) : gbufferModelViewInverse[0].xyz;
    return fract(cameraPosition) - relativeEyePosition + forward * 0.32
        + side * (hand == 0 ? 0.31 : -0.31) - vec3(0.0, 0.32, 0.0);
}

int rtHandCell(ivec3 cell) {
    return cell.x + 20 * (cell.y + 20 * cell.z);
}

// Visibility lives on a fixed world lattice. Interpolate only on the
// surface's two tangent axes. Distance and incidence remain per fragment.
vec3 rtHandLighting(vec3 point, vec3 normal) {
    if (rtHandLevel(0) + rtHandLevel(1) == 0 || rtPlayerHigh.w != frameCounter + 1) return vec3(0.0);
    vec3 grid = point - 0.5;
    vec3 magnitude = abs(normal);
    int axis = magnitude.x >= max(magnitude.y, magnitude.z) ? 0 : (magnitude.y >= magnitude.z ? 1 : 2);
    grid[axis] = floor(point[axis] + normal[axis] * 0.025);
    int a = (axis + 1) % 3;
    int b = (axis + 2) % 3;
    ivec3 base = ivec3(floor(grid)) - ivec3(floor(fract(cameraPosition) - relativeEyePosition)) + 10;
    if (any(lessThan(base, ivec3(0))) || any(greaterThanEqual(base, ivec3(20)))) return vec3(0.0);
    vec2 f = fract(vec2(grid[a], grid[b]));
    vec3 sum = vec3(0.0);
    for (int hand = 0; hand < 2; ++hand) {
        int level = rtHandLevel(hand);
        if (level == 0) continue;
        vec3 ray = uintBitsToFloat(rtHeldOrigins[hand].xyz) - point;
        float distance = length(ray);
        if (distance >= min(float(level), 8.0)) continue;
        vec3 transfer = vec3(0.0);
        for (int i = 0; i < 4; ++i) {
            ivec3 cell = base;
            cell[a] += i & 1;
            cell[b] += i >> 1;
            if (any(greaterThanEqual(cell, ivec3(20)))) continue;
            vec2 w = mix(1.0 - f, f, vec2(i & 1, i >> 1));
            transfer += w.x * w.y * unpackUnorm4x8(rtHandPaths[rtHandCell(cell)][hand]).rgb;
        }
        float cosine = max(0.0, dot(ray, normal) / max(distance, 0.001));
        float energy = lpvSourceEnergy(distance, float(level)) * (1.0 - smoothstep(6.0, 8.0, distance));
        sum += rtHandTint(hand) * transfer * energy * (0.35 + 0.65 * cosine);
    }
    return sum;
}
#endif
