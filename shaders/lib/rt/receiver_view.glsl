#ifndef LUCULENT_RECEIVER_VIEW
#define LUCULENT_RECEIVER_VIEW

// Keep the entire secondary-ray domain resident even when it is off screen.
bool wlKeepWorldLighting(vec3 relative, float footprint) {
    vec3 extent = vec3(35.0, 19.0, 35.0);
    return all(lessThanEqual(abs(relative) + footprint, extent));
}

// Both native water-exit geometry grids span 64 × 32 × 64 blocks.
// Keep their receivers resident, plus areas the ordinary view can reach.
bool wlMayShade(vec3 centre, vec3 extent) {
    vec3 support = extent + 2.0; // Tangent interpolation can cross a block edge.
    vec3 secondaryRange = vec3(33.0, 17.0, 33.0);
    if (all(lessThanEqual(abs(centre), secondaryRange + support))) return true;

    // The support point furthest inside each clip plane bounds every point
    // of the box. Two viewport pixels cover jitter and border reconstruction.
    mat4 clipRows = transpose(gbufferProjection * gbufferModelView);
    vec2 pad = 1.0 + 4.0 / max(vec2(viewWidth, viewHeight), vec2(1.0));
    vec4 point = vec4(centre, 1.0);
    for (int axis = 0; axis < 2; ++axis) {
        vec4 middle = clipRows[3] * pad[axis];
        vec4 left = middle + clipRows[axis];
        vec4 right = middle - clipRows[axis];
        if (dot(point, left) + dot(support, abs(left.xyz)) < 0.0
            || dot(point, right) + dot(support, abs(right.xyz)) < 0.0) return false;
    }
    return true;
}

#endif
