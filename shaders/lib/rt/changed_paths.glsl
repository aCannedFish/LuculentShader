// A partial solve partitions the old list and today's lamp queries using
// the same physical block and the same bounds. All positions are relative
// to the receiver centre, in half-block units.
bool wlPartialSolve;
vec3 wlChangeCentre = vec3(0.0);
vec3 wlChangeExtent = vec3(0.0);

uvec3 wlOccupiedAxes(uvec3 data) {
    return uvec3(data.y & 65535u, data.z, data.y >> 16u);
}

// Reconstruct the previous dynamic contribution over the exact saved reach.
// A mismatched tile identity or static signature requires a complete solve.
// Include both old and new footprints so lamps can be revealed as well as hidden.
bool wlPrepareChange(ivec3 cell, uint reach, uint previousDynamic) {
    uvec3 axes = uvec3(reach) >> uvec3(0, 10, 20);
    ivec3 centre = 2 * cell + 1;
    ivec3 lower = centre - ivec3(axes & 31u);
    ivec3 upper = centre + ivec3((axes >> 5u) & 31u);
    ivec3 first = lower >> 4;
    ivec3 last = upper >> 4;
    ivec3 low = ivec3(64);
    ivec3 high = ivec3(-64);
    uint bank = 1u - (uint(frameCounter) & 1u);
    uint prior = 0u;
    for (int z = first.z; z <= last.z; ++z) {
        for (int y = first.y; y <= last.y; ++y) {
            for (int x = first.x; x <= last.x; ++x) {
                ivec3 tile = ivec3(x, y, z);
                uint slot = wlFindLit(tile, bank);
                if (slot >= wlTileCount) continue;
                uvec4 old = wlPriorShadow[slot];
                if (old.w != wlKey(tile)) return false;
                uvec3 current = wlShadowBounds[slot].xyz;
                if ((old.x | current.x) == 0u) continue;
                uvec3 mask = wlHalfCellMask(lower - tile * 16, upper - tile * 16);
                uvec3 before = wlOccupiedAxes(old.xyz);
                uvec3 after = wlOccupiedAxes(current);
                bool wasInside = old.x != 0u && all(notEqual(mask & before, uvec3(0u)));
                bool isInside = current.x != 0u && all(notEqual(mask & after, uvec3(0u)));
                if (wasInside) prior += wlHash(old.x ^ old.w);
                if ((!wasInside && !isInside) || all(equal(current, old.xyz))) continue;
                uvec3 swept = before | after;
                ivec3 offset = tile * 16 - centre;
                low = min(low, offset + findLSB(swept));
                high = max(high, offset + findMSB(swept) + 1);
            }
        }
    }
    if (prior != previousDynamic || any(greaterThan(low, high))) return false;
    // Retained contributions still need their original reach on later frames.
    wlReachNegative = vec3(centre - lower) * 0.5;
    wlReachPositive = vec3(upper - centre) * 0.5;
    wlChangeCentre = vec3(low + high) * 0.5;
    wlChangeExtent = vec3(high - low) * 0.5 + 1.0;
    return true;
}

// The centre ray expanded by half a block encloses every area sample.
// Test the segment against the expanded box on its three face normals
// and the three axes perpendicular to both the ray and a box edge.
bool wlChangedPath(ivec3 emitter, ivec3 cell) {
    vec3 middle = vec3(emitter - cell);
    vec3 offset = middle - wlChangeCentre;
    vec3 span = abs(middle);
    if (any(greaterThan(abs(offset), span + wlChangeExtent))) return false;
    vec3 crossExtent = span.yzx * wlChangeExtent.zxy + span.zxy * wlChangeExtent.yzx;
    return all(lessThanEqual(abs(cross(middle, offset)), crossExtent));
}
