// A current-frame opaque face may answer another bundle from the same
// receiver. Neither a partial face nor an arbitrary triangle can seed it.
const uint wlTileBlockerMinimumSources = 2048u;

bool wlTileBlockerAvailable(uvec2 blocker, ivec3 receiver, uint previousBank) {
    int axis = int(blocker.y >> 4u);
    if (blocker.y == 0u || axis >= 3 || !wlCompleteOpaqueFace(blocker.y & 15u)) return false;
    if (any(greaterThan(abs(receiver - ivec3(floor(cameraPosition))), ivec3(1024)))) return false;

    ivec3 face = wlPosition(blocker.x, receiver);
    ivec3 approach = face;
    if (face[axis] > receiver[axis]) --approach[axis];
    ivec3 bin = approach >> 1;
    uint tile = wlFindLit(bin >> 2, previousBank);
    if (tile >= wlTileCount || !wlSupportsBin(tile, previousBank, bin)) return false;

    // The compact-face producer marks both bins at an even boundary.
    int offset = face[axis] - 2 * bin[axis];
    return (wlBinHeads[wlBinAddress(tile, bin)] & wlBinPlane(axis, offset)) != 0u;
}

// The source list is already scoped to a single physical eight-block tile.
// Low world-key bits are its exact coordinates even when a world key wraps.
ivec3 wlTileBlockerSourceCell(uint key) {
    return ivec3(uvec3(key, key >> 22u, key >> 11u) & 7u);
}

bool wlTileBlockerAdjacent(uint previous, uint current) {
    ivec3 distance = abs(wlTileBlockerSourceCell(previous) - wlTileBlockerSourceCell(current));
    return distance.x + distance.y + distance.z == 1;
}

// Project the native tap bounds onto the opaque plane. With a positive
// denominator throughout the bundle, the interval encloses every tap. The
// strict interior and endpoint margins leave lattice and DDA ties to stock.
bool wlTileBlockerCoversBundle(uvec2 blocker, ivec3 receiver, vec3 delta, vec3 radius) {
    const float guard = 0.002;
    int axis = int(blocker.y >> 4u);
    ivec3 face = wlPosition(blocker.x, receiver);
    vec3 local = vec3(receiver - face) + 0.5;
    float plane = -local[axis];
    float axial = sign(plane) * delta[axis];
    float nearest = axial - radius[axis];
    if (nearest <= abs(plane) + guard) return false;

    int a = (axis + 1) % 3;
    int b = (axis + 2) % 3;
    vec2 low = vec2(delta[a] - radius[a], delta[b] - radius[b]);
    vec2 high = vec2(delta[a] + radius[a], delta[b] + radius[b]);
    float first = abs(plane) / (axial + radius[axis]);
    float last = abs(plane) / nearest;
    vec2 offset = vec2(local[a], local[b]);
    vec2 lo = offset + min(low * first, low * last);
    vec2 hi = offset + max(high * first, high * last);
    return all(greaterThan(lo, vec2(guard))) && all(lessThan(hi, vec2(1.0 - guard)));
}
