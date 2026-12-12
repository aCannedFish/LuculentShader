// Estimate the first diffuse bounce in fixed azimuth sectors. A sector
// can return light only from a facing, visible receiver of direct light.
// The missing solid angle is filled from the world-space irradiance cache.
#if GI_QUALITY >= 3
const int rtGiSectors = 10;
#elif GI_QUALITY == 2
const int rtGiSectors = 8;
#else
const int rtGiSectors = 6;
#endif

// Camera-facing occluders can separate two surfaces that are both visible
// on screen. Test the perspective-correct midpoint against pre-hand depth.
float rtBounceVisibility(ivec2 here, ivec2 there, float z0, float z1) {
    ivec2 middle = (here + there) >> 1;
    float raw = texelFetch(depthtex2, middle, 0).r;
    float depth = near * far / max(far - raw * (far - near), 1e-5);
    float segment = 2.0 * z0 * z1 / max(z0 + z1, 0.001);
    float tolerance = 0.03 + segment * 0.003;
    return smoothstep(-tolerance, 0.0, depth - segment);
}

// The pre-hand depth layer cannot describe a glass slab. In a scene with
// transmissive geometry, reject ambiguous segments instead of bouncing
// unfiltered colour through the pane. The cached RGB links handle these.
bool rtBounceNeedsWorld(vec3 origin, vec3 delta) {
#ifndef RT_GI_SCALAR_ONLY
    for (int i = 1; i <= 3; ++i) {
        vec3 point = origin + (0.25 * float(i)) * delta;
        ivec3 cell = ivec3(floor(point)) + rtExtent / 2;
        if (!lpvInside(cell)) return true;
        uint material = rtNativeCells[lpvIndex(cell)];
        if (lpvKind(material) == LPV_GLASS || lpvOpaque(material)) return true;
    }
#endif
    return false;
}

// The payload is valid only on primary, non-deferred terrain. Checking
// the pre-hand colour tag also rejects sky, entities and old attachment data.
vec4 rtScreenBounce(ivec2 pixel, ivec2 size, WlLateTerrain p) {
    vec3 viewNormal = mat3(gbufferModelView) * p.geometric;
    vec3 origin = (gbufferModelViewInverse * vec4(p.position, 1.0)).xyz + fract(cameraPosition);
    float depth = -p.position.z;
    float scale = 0.5 * float(size.y) * gbufferProjection[1][1] / max(depth, 0.1);
    float reach = min(6.0 * scale, 0.56 * float(size.y));
    vec4 result = vec4(0.0);
    // Interleave four fixed phases. Neighbouring receivers then sample
    // different directions without changing the pattern between frames.
    ivec2 parity = (pixel >> 1) & 1;
    float phase = (float(2 * parity.x + (parity.y ^ parity.x)) + 0.5) * 0.25;
    for (int sector = 0; sector < rtGiSectors; ++sector) {
        float angle = TAU * (float(sector) + phase) / float(rtGiSectors);
        vec2 axis = vec2(cos(angle), sin(angle));
        // Grow the footprint geometrically. Nearby blockers cover the
        // sector first, leaving only the remaining angle for far surfaces.
        float horizon = 0.0;
        for (int j = 0; j < 4; ++j) {
            float r = (float(j) + 0.5 + phase) * 0.25;
            float radius = 1.5 + reach * r * r;
            ivec2 tap = pixel + ivec2(round(axis * radius));
            ivec2 border = min(tap, size - tap - 1);
            if (any(lessThan(border, ivec2(0)))) break;
            float tag = texelFetch(colortex15, tap, 0).a;
            if (!wlHasTerrainLight(tag)) continue;
            vec4 samplePos = texelFetch(colortex8, tap, 0);
            vec3 delta = samplePos.xyz - p.position;
            float d2 = dot(delta, delta);
            if (d2 < 0.0004 || d2 > 64.0) continue;
            vec3 ray = delta * inversesqrt(d2);
            float cosine = max(0.0, dot(viewNormal, ray) - 0.012);
            // Follow the actual solid angle that survives the tangent
            // horizon. The contribution is cosine weighted at the donor.
            float projected = cosine;
            if (projected <= horizon) continue;
            vec3 sourceNormal = wlUnpackTerrainNormal(uint(samplePos.w) & 0xfffffu);
            float facing = dot(sourceNormal, -(mat3(gbufferModelViewInverse) * ray));
            float weight = (projected - horizon) * max(facing, 0.0);
            horizon = projected;
            if (weight <= 0.0) continue;
            vec3 relative = (gbufferModelViewInverse * vec4(samplePos.xyz, 1.0)).xyz;
            if (wlDeferTerrainLocal(relative)) continue;
            weight *= rtBounceVisibility(pixel, tap, depth, -samplePos.z);
            weight *= smoothstep(0.0, 8.0, float(min(border.x, border.y)));
            weight *= 1.0 - smoothstep(16.0, 64.0, d2);
            if (weight <= 0.0) continue;
            if (rtBounceNeedsWorld(origin, mat3(gbufferModelViewInverse) * delta)) continue;
            vec3 outgoing = rtReadBounce(texelFetch(colortex10, tap, 0));
            result += vec4(outgoing, 1.0) * weight;
        }
    }
    return result / float(rtGiSectors);
}

// A miss reuses the eight already-traced connections from the air cell.
// Neither a missing world group nor a blocked connection contributes.
// Only partial cells require an additional short visibility query.
vec3 rtBounceRemainder(vec3 relative, vec3 normal) {
    ivec3 camera = ivec3(floor(cameraPosition));
    ivec3 cell = camera + ivec3(floor(relative));
    ivec3 base = rtProbeBase(cell);
    if (!rtSameLinkGroup(base)) return vec3(0.0);
    int link = rtProbeLinkIndex(cell);
#if SIMPLE_DIMENSION == -1
    if ((rtProbeAdjacent[link] & rtDarkProbeGroup) != 0u) return vec3(0.0);
#endif
    RtLinkBits paths = rtSurfaceLinkWords(link);
    if (paths == RtLinkBits(0u)) return vec3(0.0);
    // A partial block may divide the cell. Only its own short connection
    // can establish that the cached world links are on the correct side.
    ivec3 nativeCell = cell - lpvOrigin(cameraPosition);
    if (lpvVoxel(nativeCell) != 0u && !lpvFullCubeGeometry(nativeCell)
        && !rtDirectTap(relative, cell, camera)) return vec3(0.0);
    vec3 f = (vec3(camera - (base * 4 + 2)) + relative) * 0.25;
    int axis = abs(normal.x) > abs(normal.y) ? 0 : 1;
    if (abs(normal.z) > abs(normal[axis])) axis = 2;
    int face = 2 * axis + int(normal[axis] < 0.0);
    vec3 sum = vec3(0.0);
    float mass = 0.0;
    vec3 cameraFromBase = vec3(camera - base * 4) + fract(cameraPosition);
    vec3 low = (1.0 - f) * rtGiKnotSupport(cameraFromBase);
    vec3 high = f * rtGiKnotSupport(cameraFromBase - 4.0);
    for (int i = 0; i < rtInterpolationCorners; ++i) {
        vec3 transfer = vec3((paths >> uint(4 * i)) & 15u) / 15.0;
        float visible = max(transfer.r, max(transfer.g, transfer.b));
        if (visible <= 0.0) continue;
        ivec3 corner = rtProbeCorner(i);
        vec3 w = mix(low, high, vec3(corner));
        float weight = w.x * w.y * w.z;
        int slot = rtProbeIndex(base + corner);
        sum += rtProbes[slot].energy[face].rgb * transfer * weight;
        mass += weight * smoothstep(0.0, 0.25, visible);
    }
    float missing = 1.0 - clamp(mass, 0.0, 1.0);
    return sum / (mass + 0.15 * missing * missing);
}

// One shared world lookup per 4x4 full-resolution footprint on flat
// surfaces. Disjoint receivers keep independent world visibility, even
// when they are only a pixel apart on either side of a thin wall.
shared vec4 rtQuadPosition[16];
shared vec4 rtQuadEnergy[16];

vec4 rtHybridBounce(ivec2 pixel, ivec2 size, WlLateTerrain p, bool valid) {
    vec3 relative = (gbufferModelViewInverse * vec4(p.position, 1.0)).xyz + fract(cameraPosition);
    relative += p.geometric * 0.025;
    bool interior;
    float coverage = valid ? rtGiCoverage(relative, ivec3(floor(cameraPosition)), interior) : 0.0;
    vec4 screen = vec4(0.0);
    if (coverage > 0.0) screen = rtScreenBounce(pixel, size, p);
    // A single near-tangent hit should not replace light from other
    // directions. The confidence function is independent of quality.
    float screenWeight = screen.a / (screen.a + 0.12 * (1.0 - screen.a));
    vec3 incident = screen.rgb * (GI_REFLECTANCE / max(screen.a, 0.001));
    ivec2 lane = ivec2(gl_LocalInvocationID.xy);
    int group = (lane.x >> 1) + 4 * (lane.y >> 1);
    bool anchor = ((lane.x | lane.y) & 1) == 0;
    if (anchor) {
        rtQuadPosition[group] = vec4(relative, coverage > 0.0 ? float(wlPackTerrainNormal(p.geometric)) : -1.0);
        rtQuadEnergy[group] = vec4(0.0);
    }
    barrier();
    vec4 first = rtQuadPosition[group];
    vec3 plane = wlUnpackTerrainNormal(uint(max(first.w, 0.0)));
    bool share = first.w >= 0.0 && all(equal(ivec3(floor(first.xyz)), ivec3(floor(relative))))
        && dot(plane, p.geometric) > 0.999 && abs(dot(plane, first.xyz - relative)) < 0.01;
    bool need = coverage > 0.0 && screenWeight < 1.0;
    vec3 world = vec3(0.0);
    // Always fill a valid anchor. A bright neighbour may still need
    // missing angles even if this anchor's screen estimate is complete.
    bool evaluateWorld = anchor ? coverage > 0.0 : need && !share;
    if (evaluateWorld) world = rtBounceRemainder(relative, p.geometric);
    if (anchor && evaluateWorld) rtQuadEnergy[group] = vec4(world, 1.0);
    barrier();
    if (need && !anchor && share) {
        vec4 value = rtQuadEnergy[group];
        world = value.rgb;
    }
    // A narrow, bright patch cannot represent an entire hemisphere.
    // Preserve hue and let the measured solid angle carry any excess.
    float ceiling = max(0.02, 2.0 * luma(world));
    float blend = min(screenWeight, screen.a + ceiling / max(0.001, luma(incident)));
    vec3 energy = mix(world, incident, blend);
    return valid ? vec4(energy * (GI_STRENGTH * coverage), blend) : vec4(0.0,0.0,0.0,-1.0);
}
