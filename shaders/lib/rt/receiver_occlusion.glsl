#ifndef LUCULENT_RECEIVER_OCCLUSION
#define LUCULENT_RECEIVER_OCCLUSION

// A previous depth sample proposes a plane. The proof only uses front-facing
// opaque native triangles submitted in the current frame. A moved block,
// atlas cutout, fading chunk, unobserved face or missing slot leaves the tile live.
bool wlCoveredByPlane(vec3 centre, float radius, int axis, int height) {
    // View bob and third-person transforms can shift the raster eye relative
    // to cameraPosition. Prove coverage from the origin of the actual view rays.
    vec3 eyeShift = gbufferModelViewInverse[3].xyz;
    centre -= eyeShift;
    vec3 relativeEye = fract(cameraPosition) + eyeShift;
    ivec3 eyeCell = ivec3(floor(cameraPosition)) + ivec3(floor(relativeEye));
    vec3 fraction = fract(relativeEye);
    float plane = float(height - eyeCell[axis]) - fraction[axis];
    float depth = abs(centre[axis]);
    if (plane * centre[axis] <= 0.0 || abs(plane) + 0.01 >= depth - radius) return false;

    // Bound the full perspective footprint on the plane, including all eight
    // corners of the receiver box. Keep boundary cells on both sides of a seam.
    int a = (axis + 1) % 3;
    int b = (axis + 2) % 3;
    float nearT = abs(plane) / (depth + radius);
    float farT = abs(plane) / (depth - radius);
    vec3 viewZ = transpose(gbufferModelView)[2].xyz;
    float minViewDepth = -dot(viewZ, centre) - dot(abs(viewZ), vec3(radius));
    if (nearT * minViewDepth <= near + 0.02) return false;
    vec2 lower = vec2(centre[a], centre[b]) - radius;
    vec2 upper = vec2(centre[a], centre[b]) + radius;
    vec2 eyeOffset = vec2(fraction[a], fraction[b]);
    ivec2 first = ivec2(floor(eyeOffset + min(lower * nearT, lower * farT) - 0.002));
    ivec2 last = ivec2(floor(eyeOffset + max(upper * nearT, upper * farT) + 0.002));
    if (any(greaterThan(last - first, ivec2(14)))) return false;

    ivec3 cell = eyeCell;
    cell[axis] = height;
    for (int y = first.y; y <= last.y; ++y) {
        cell[b] = eyeCell[b] + y;
        for (int x = first.x; x <= last.x; ++x) {
            cell[a] = eyeCell[a] + x;
            uint slot = wlFindReceiver(cell);
            if (slot >= wlReceiverCount || wlReadReceiverHeight(slot) != cell.y) return false;
            uint halves = (wlReadFaceMasks(slot) >> uint(12 + 4 * axis)) & 15u;
            if ((halves & 9u) != 9u && (halves & 6u) != 6u) return false;
        }
    }
    return true;
}

bool wlReceiverOccluded(vec3 centre) {
    const float radius = 6.0; // Tile half-width plus the four-tap surface footprint.
    if (frameCounter < 2 || isEyeInWater != 0
        || all(lessThanEqual(abs(centre), vec3(33.0, 17.0, 33.0) + radius))) return false;
    vec3 previous = centre + (cameraPosition - previousCameraPosition);
    vec4 view = gbufferPreviousModelView * vec4(previous, 1.0);
    vec4 clip = gbufferPreviousProjection * view;
    if (clip.w <= 0.0) return false;
    vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
    if (any(lessThanEqual(uv, vec2(0.0))) || any(greaterThanEqual(uv, vec2(1.0)))) return false;
    float observed = texelFetch(colortex13, ivec2(uv * vec2(textureSize(colortex13, 0))), 0).a;
    if (observed <= 0.0 || observed >= -view.z) return false;
    vec3 hint = previous * (observed / max(-view.z, 0.001));
    ivec3 plane = ivec3(floor(previousCameraPosition)) + ivec3(round(fract(previousCameraPosition) + hint));
    // Terrain roofs and floors occur most often, followed by vertical walls.
    return wlCoveredByPlane(centre, radius, 1, plane.y)
        || wlCoveredByPlane(centre, radius, 0, plane.x)
        || wlCoveredByPlane(centre, radius, 2, plane.z);
}
#endif
