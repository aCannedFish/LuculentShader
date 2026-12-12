#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/trace.glsl"
#include "/lib/rt/lights.glsl"
#include "/lib/rt/probes.glsl"
#include "/lib/rt/dirty.glsl"
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(16, 8, 16);
const uint reuseLinks = 0u;
const uint clearLinks = 1u;
const uint traceLinks = 2u;
shared uint linkAction;
shared uint validCorners;
shared uint hasColour;
shared uint unoccludedLinks;
shared vec3 endpoints[8];

#if SIMPLE_DIMENSION == -1
// A probe may retain history even when no emitter was registered this frame.
// Test the six actual RGB lobes after the probe update, including ring slots
// whose stale data can only prevent this shortcut. Alpha stores relocation.
shared uint cornerLit[8];
uint rtCornerHasLight(ivec3 key) {
    int slot = rtProbeIndex(key);
    for (int face = 0; face < 6; ++face) {
        if (any(notEqual(rtProbes[slot].energy[face].rgb, vec3(0.0)))) return 1u;
    }
    return 0u;
}
#endif

// An empty indexed macrocell contains no native triangles. When the box of
// every receiver and valid endpoint lies in such cells, every segment inside
// it is unobstructed. Unknown, incomplete and out-of-volume paths use the DDA.
bool rtEmptyLinkBounds(vec3 low, vec3 high) {
    if (rtFrame != uint(frameCounter) + 1u || (rtOverflow & 2u) != 0u) return false;
    ivec3 first = rtBin(low);
    ivec3 last = rtBin(high);
    if (!rtInGrid(first) || !rtInGrid(last)) return false;
    first /= 4;
    last /= 4;
    for (int z = first.z; z <= last.z; ++z) {
        for (int y = first.y; y <= last.y; ++y) {
            for (int x = first.x; x <= last.x; ++x) {
                if (rtMacro[x + 8 * (y + 4 * z)] != 0u) return false;
            }
        }
    }
    return true;
}

// Reuse links only while the same enclosing geometry and probe positions are
// present. Ignore irradiance changes: they cannot alter path visibility.
void main() {
#if GI_QUALITY > 0
    ivec3 cameraCell = ivec3(floor(cameraPosition));
    ivec3 base = rtProbeBase(cameraCell) - rtProbeCount / 2 + ivec3(gl_WorkGroupID);
    ivec3 cell = base * 4 + 2 + ivec3(gl_LocalInvocationID);
    uint index = gl_LocalInvocationIndex;
#if SIMPLE_DIMENSION == -1
    if (index < 8u)
        cornerLit[index] = rtCornerHasLight(base + rtProbeCorner(int(index)));
#endif
    if (index == 0u) {
        uint signature = rtPositionHash(base);
        uint valid = 0u;
        uint clearMask = 0u;
        vec3 low = vec3(base * 4 + 2 - cameraCell) + 0.5;
        // Positive-axis adjacency reaches one more cell than the eight probe
        // sample origins. Include these endpoints in the empty-volume proof.
        vec3 high = low + 4.0;
        for (int i = 0; i < 8; ++i) {
            ivec3 key = base + rtProbeCorner(i);
            int slot = rtProbeIndex(key);
            if (rtProbeValid(key, slot)) {
                valid |= 1u << uint(i);
                clearMask |= 15u << uint(4 * i);
                endpoints[i] = rtProbeRelative(key, slot, cameraCell);
                low = min(low, endpoints[i]);
                high = max(high, endpoints[i]);
                ivec3 relocated = ivec3(floor(endpoints[i])) + cameraCell;
                signature = rtMixBits(signature ^ rtPositionHash(relocated));
            }
            signature = rtMixBits(signature ^ rtSceneHash[rtRingTile(key)]);
        }
        // At the scrolling capture boundary a formerly missing ray may become observable.
        ivec3 edge = abs(base * 4 + 4 - cameraCell);
        if (any(greaterThanEqual(edge, rtExtent / 2 - 5))) {
            signature ^= rtPositionHash(cameraCell);
        }
        signature ^= valid ^ rtMixBits(rtOverflow);
        int group = rtProbeIndex(base);
        ivec4 previous = rtLinkGroups[group];
        int stamp = frameCounter + 1;
        bool reusable = all(equal(previous.xyz, base)) && rtLinkSignatures[group] == signature
            && previous.w > 0 && previous.w < stamp && stamp - previous.w <= 32;
        if (reusable) {
            linkAction = reuseLinks;
        } else {
            linkAction = valid == 0u || rtEmptyLinkBounds(low, high) ? clearLinks : traceLinks;
            rtLinkSignatures[group] = signature;
        }
        hasColour = 0u;
        rtLinkGroups[group] = ivec4(base, stamp);
        validCorners = valid;
        unoccludedLinks = clearMask;
    }
    barrier();
    int slot = rtProbeLinkIndex(cell);
    uint energyFlag = 0u;
#if SIMPLE_DIMENSION == -1
    uint lit = cornerLit[0] | cornerLit[1] | cornerLit[2] | cornerLit[3]
             | cornerLit[4] | cornerLit[5] | cornerLit[6] | cornerLit[7];
    energyFlag = lit == 0u ? rtDarkProbeGroup : 0u;
#endif
    if (linkAction == reuseLinks) {
        // A moving or partially rebuilt capture can stop seeing glass while
        // a still-valid group retains its previously measured coloured links.
#if SIMPLE_DIMENSION == -1
        // Irradiance can change independently of the visibility signature.
        rtProbeAdjacent[slot] = (rtProbeAdjacent[slot] & ~rtDarkProbeGroup) | energyFlag;
#endif
        if ((rtProbeAdjacent[slot] & 8u) != 0u) atomicOr(hasColour, 1u);
        barrier();
        if (gl_LocalInvocationIndex == 0u && hasColour != 0u)
            atomicExchange(rtTransportFrame[0].x, uint(frameCounter) + 1u);
        return;
    }
    if (linkAction == clearLinks) {
        rtProbeLinks[slot] = unoccludedLinks;
        rtProbeAdjacent[slot] = (validCorners != 0u ? 7u : 0u) | energyFlag;
        return;
    }
    vec3 origin = vec3(cell - cameraCell) + 0.5;
    uvec3 links = uvec3(0u);
    for (int i = 0; i < rtInterpolationCorners; ++i) {
        if ((validCorners & (1u << uint(i))) == 0u) continue;
        vec3 delta = endpoints[i] - origin;
        float distance = length(delta);
        vec3 transfer = distance <= 0.002 ? vec3(1.0)
            : rtVisibility(origin, delta / distance, distance - 0.001);
        links |= uvec3(round(clamp(transfer, vec3(0.0), vec3(1.0)) * 15.0)) << uint(4 * i);
    }
    rtProbeLinks[slot] = links.r;
    bool chromatic = any(notEqual(links.gb, uvec2(links.r)));
    if (chromatic) rtProbeGreenBlue[slot] = links.gb;
    uint adjacent = chromatic ? 8u : 0u;
    for (int axis = 0; axis < 3; ++axis) {
        vec3 direction = vec3(0.0);
        direction[axis] = 1.0;
        RtHit hit;
        if (rtSceneHit(origin, direction, 0.9999, true, hit) == RT_CLEAR)
            adjacent |= 1u << uint(axis);
    }
    rtProbeAdjacent[slot] = adjacent | energyFlag;
    if (chromatic) atomicOr(hasColour, 1u);
    barrier();
    if (gl_LocalInvocationIndex == 0u && hasColour != 0u)
        atomicExchange(rtTransportFrame[0].x, uint(frameCounter) + 1u);
#endif
}
