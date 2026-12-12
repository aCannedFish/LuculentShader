#ifndef LUCULENT_RIVER_TRACE
#define LUCULENT_RIVER_TRACE
// Only secondary reflection and water-to-air rays use this query. The colour
// seen through water from the air stays attached to the original raster pixel.
#include "/lib/atmosphere/clouds_water.glsl"
#include "/lib/core/space_forward.glsl"
#include "/lib/lighting/shadow_filter_water.glsl"
#include "/lib/water/surface_access.glsl"
#include "/lib/water/lightmap_snapshot.glsl"
#include "/lib/water/reflected_environment.glsl"
#include "/lib/water/river_medium.glsl"
#include "/lib/rt/radiance.glsl"

uniform sampler2D colortex6;
uniform sampler2D colortex9;
uniform sampler2D colortex14;
uniform sampler2D depthtex2;

// Decode the viewer-facing optical normal supplied by the native fluid face.
vec3 riverNormal(vec2 packedNormal) {
    vec2 oct = packedNormal * 2.0 - 1.0;
    vec3 n = vec3(oct, 1.0 - abs(oct.x) - abs(oct.y));
    n.xy += mix(vec2(1.0), vec2(-1.0), step(vec2(0.0), n.xy)) * max(-n.z, 0.0);
    return normalize(n);
}

vec2 riverProject(vec3 position, vec2 size) {
    vec4 clip = gbufferProjection * vec4(position, 1.0);
    return (clip.xy / clip.w * 0.5 + 0.5) * size;
}

// Decode only native axis-aligned terrain labels. Actors, leaves and other
// irregular receivers use the actual finite area of the observed depth pixel.
vec3 riverFaceNormal(float label) {
    int face = int(fract(label) * 16.0);
    if (face < 1 || face > 6 || label >= 2.5) return vec3(0.0);
    vec3 axis = vec3(0.0);
    axis[(face - 1) / 2] = (face & 1) == 1 ? 1.0 : -1.0;
    return mat3(gbufferModelView) * axis;
}

// A primary sample may light a secondary triangle only when its measured
// position is on that triangle's plane and ray footprint. This rejects the
// opaque bank lying in front of a reflected player or a more distant wall.
bool riverVisibleHit(vec3 point, vec3 viewNormal, out ivec2 pixel) {
    if (point.z >= -near) return false;
    ivec2 size = textureSize(depthtex2, 0);
    vec2 p = riverProject(point, vec2(size));
    if (any(lessThan(p, vec2(0.0))) || any(greaterThanEqual(p, vec2(size)))) return false;
    pixel = ivec2(p);
    float depth = texelFetch(depthtex2, pixel, 0).r;
    if (depth >= 0.999999) return false;
    vec3 measured = screenToView((vec2(pixel) + 0.5) / vec2(size), depth);
    vec3 axis = riverFaceNormal(texelFetch(colortex6, pixel, 0).a);
    float footprint = max(0.004, -point.z * abs(gbufferProjectionInverse[1][1]) * 3.0 / size.y);
    if (dot(axis,axis) < 0.5) return length(measured - point) <= footprint;
    return dot(axis, viewNormal) > 0.999 && abs(dot(axis, measured - point)) < max(0.003, -point.z * 0.00022);
}

#ifdef WATER_REFLECTION_PASS
// Integrate the finite footprint of a water reflection in native HDR.
// Only texels on the verified receiver plane may contribute. A foreground
// hand, unrelated bank or sky texel cannot spread its colour into this hit.
vec3 riverFilteredReceiver(sampler2D scene, vec3 point, vec3 origin, vec3 ray, ivec2 centre) {
    vec2 size = vec2(textureSize(depthtex2, 0));
    vec4 original = texelFetch(scene, centre, 0);
    vec3 normal = riverFaceNormal(original.a);
    if (dot(normal, normal) < 0.5) return original.rgb;
    vec2 projected = riverProject(point, size);
    float angleRatio = abs(dot(normalize(point), normal)) / max(abs(dot(ray, normal)), 0.05);
    float spread = float(RT_OPTICS_STRIDE) * (length(origin) + length(point - origin))
                 / max(-point.z, near) * sqrt(angleRatio);
    // A one-pixel box is bilinear at a subpixel hit. The Low grid can cover
    // up to three native pixels per axis; no additional render target is needed.
    float width = clamp(spread, 1.0, 3.0);
    vec2 lo = projected - 0.5 * width;
    vec2 hi = projected + 0.5 * width;
    ivec2 base = ivec2(floor(lo));
    float tolerance = max(0.003, -point.z * 0.00022);
    vec3 total = vec3(0.0);
    float covered = 0.0;
    for (int y=0; y<4; ++y) {
        for (int x=0; x<4; ++x) {
            ivec2 pixel = base + ivec2(x,y);
            vec2 cell = vec2(pixel);
            vec2 span = max(min(hi, cell + 1.0) - max(lo,cell), vec2(0.0));
            float weight = span.x * span.y;
            if (weight <= 0.0 || any(lessThan(pixel,ivec2(0))) || any(greaterThanEqual(pixel,ivec2(size)))) continue;
            vec4 sampleValue = texelFetch(scene, pixel, 0);
            if (int(fract(sampleValue.a) * 16.0) != int(fract(original.a) * 16.0) || sampleValue.a >= 2.5) continue;
            float depth = texelFetch(depthtex2,pixel,0).r;
            if (depth >= 0.999999) continue;
            vec3 samplePoint = screenToView((cell + 0.5)/size, depth);
            weight *= 1.0 - smoothstep(tolerance, 2.0*tolerance, abs(dot(samplePoint - point, normal)));
            total += weight * sampleValue.rgb;
            covered += weight;
        }
    }
    return covered > 0.00001 ? total / covered : original.rgb;
}
#endif

// Intersect the ray with the plane witnessed by a native depth texel.
// Regular air-side water can integrate partial coverage at a vertical edge.
float riverPixelCoverage(ivec2 pixel, vec2 size, vec3 start, vec3 ray,
                         float limit, float footprint, out float travel) {
    float depth = texelFetch(depthtex2, pixel, 0).r;
    if (depth >= 0.999999) return 0.0;
    vec3 observed = screenToView((vec2(pixel) + 0.5) / size, depth);
    vec3 n = riverFaceNormal(texelFetch(colortex6, pixel, 0).a);
    vec3 delta = observed - start;
    if (dot(n,n) < 0.5) {
        travel = dot(delta, ray);
        float width = max(0.003, -observed.z * abs(gbufferProjectionInverse[1][1]) * 2.0 / size.y);
        if (length(delta - travel * ray) > width) return 0.0;
    } else {
        float cosine = dot(n,ray);
        if (cosine >= -0.0001) return 0.0;
        travel = dot(n,delta) / cosine;
    }
    if (travel <= 0.003 || travel > limit) return 0.0;
    vec3 point = start + travel * ray;
    if (point.z >= -near) return 0.0;
    vec2 offset = abs(riverProject(point, size) - vec2(pixel) - 0.5);
    float extent = max(offset.x, offset.y);
    if (extent <= 0.5001) return 1.0;
#ifdef WATER_REFLECTION_PASS
    if (footprint > 0.0 && extent < 0.5 + footprint && dot(n, n) > 0.5) {
        vec3 face = mat3(gbufferModelViewInverse) * n;
        if (abs(face.y) < 0.01) {
            // A texel witnesses this native block face up to its cell edge.
            // Use camera-local coordinates to retain precision far from spawn.
            vec3 shift = fract(cameraPosition) - 0.002 * face;
            vec3 first = floor(viewToWorld(observed) + shift);
            vec3 last = floor(viewToWorld(point) + shift);
            if (all(equal(first, last))) {
                return 0.5 * (1.0 - smoothstep(0.5, 0.5 + footprint, extent));
            }
        }
    }
#endif
    return 0.0;
}

// March in screen pixels. Reciprocal view depth is affine along the projected
// line, so the near/far bounds of a 64- or 16-pixel tile certify an empty
// interval. Inside an occupied tile test individual pixels within the budget.
bool riverScreenHit(vec3 start, vec3 ray, float footprint, out ivec2 pixel,
                    out float distance, out float coverage) {
    coverage = 0.0;
    float limit = far;
    if (start.z >= -near) return false;
    if (ray.z > 0.0001) limit = min(limit, (-near * 1.01 - start.z) / ray.z);
    if (limit <= 0.003) return false;
    vec3 end = start + ray * limit;
    vec2 size = vec2(textureSize(depthtex2, 0));
    vec2 first = riverProject(start,size);
    if (any(lessThan(first,vec2(0.0))) || any(greaterThanEqual(first,size))) return false;
    vec2 delta = riverProject(end,size) - first;
    float extent = max(abs(delta.x),abs(delta.y));
    if (extent < 0.001) {
        pixel = ivec2(first);
        coverage = riverPixelCoverage(pixel, size, start, ray, limit, footprint, distance);
        return coverage > 0.0;
    }
    vec2 dir = delta / extent;
    vec2 reciprocal = vec2(abs(dir.x) > 1e-6 ? 1.0 / dir.x : 1e12,
                           abs(dir.y) > 1e-6 ? 1.0 / dir.y : 1e12);
    vec2 toward = step(vec2(0.0),dir);
    bvec2 stationary = lessThanEqual(abs(dir),vec2(1e-6));
    vec2 exitPixel = (toward * size - first) * reciprocal;
    exitPixel = mix(exitPixel,vec2(1e12),stationary);
    float endPixel = min(extent,min(exitPixel.x,exitPixel.y));
    float z0 = 1.0 / -start.z;
    float slope = (1.0 / -end.z - z0) / extent;
    float cursor = 0.0;
#ifdef WATER_REFLECTION_PASS
    vec3 exits = vec3(0.0);
    ivec2 edgePixel = ivec2(0);
    float edgeDistance = 0.0;
    for (int visit=0; visit<WATER_REFLECTION_STEPS && cursor<endPixel; ++visit) {
        pixel = clamp(ivec2(first + dir * (cursor+0.0001)), ivec2(0), ivec2(size)-1);
        bool emptyInterval = false;
        for (int level=0; level<3; ++level) {
            if (cursor < exits[level]) continue;
            int side = level==0 ? 64 : (level==1 ? 16 : 4);
            ivec2 cell = pixel/side;
            vec2 edge = ((vec2(cell) + toward) * float(side) - first) * reciprocal;
            edge = mix(edge, vec2(1e12), stationary);
            float next = min(endPixel,min(edge.x,edge.y));
            vec2 bounds = vec2(0.0,65504.0);
            if (all(lessThanEqual((cell+1)*side, ivec2(size)))) {
                ivec2 address = cell;
                if (level==0) address.x += (int(size.x)+15)/16;
                vec4 packedRange = texelFetch(colortex14,address,0);
                bounds = level==2 ? packedRange.xy : packedRange.zw;
            }
            float za = 1.0/(z0+slope*cursor);
            float zb = 1.0/(z0+slope*next);
            float margin = max(0.02,0.002*max(za,zb));
            if (bounds.x>bounds.y || min(za,zb)>bounds.y+margin || max(za,zb)<bounds.x-margin) {
                cursor = max(cursor+0.001,next);
                emptyInterval = true;
                break;
            }
            exits[level] = next;
        }
        if (emptyInterval) continue;
        float tap = riverPixelCoverage(pixel, size, start, ray, limit, footprint, distance);
        if (tap == 1.0) {
            coverage = tap;
            return true;
        }
        if (tap > coverage) {
            coverage = tap;
            edgePixel = pixel;
            edgeDistance = distance;
        }
        vec2 nextPixel = (vec2(pixel) + toward - first)*reciprocal;
        nextPixel = mix(nextPixel,vec2(1e12),stationary);
        cursor = max(cursor+0.001,min(nextPixel.x,nextPixel.y));
    }
    if (coverage > 0.0) {
        pixel = edgePixel;
        distance = edgeDistance;
        return true;
    }
#else
    float insideLarge = 0.0;
    for (int visit = 0; visit < WATER_REFLECTION_STEPS && cursor < endPixel; ++visit) {
        pixel = clamp(ivec2(first + dir * (cursor + 0.0001)),ivec2(0),ivec2(size)-1);
        int side = cursor < insideLarge ? 16 : 64;
        ivec2 tile = pixel / side;
        vec2 tileEdge = (float(side) * (vec2(tile) + toward) - first) * reciprocal;
        tileEdge = mix(tileEdge,vec2(1e12),stationary);
        float next = min(endPixel,min(tileEdge.x,tileEdge.y));
        if (side == 64) tile.x += (int(size.x)+15)/16;
        vec2 bounds = texelFetch(colortex14,tile,0).zw;
        float za = 1.0 / (z0 + slope * cursor);
        float zb = 1.0 / (z0 + slope * next);
        float margin = max(0.02,0.002 * max(za,zb));
        if (bounds.x <= bounds.y && min(za,zb) <= bounds.y + margin && max(za,zb) >= bounds.x - margin) {
            if (side == 64) {
                insideLarge = max(cursor + 0.001, next);
                continue;
            }
            if (riverPixelCoverage(pixel, size, start, ray, limit, 0.0, distance) > 0.0) {
                coverage = 1.0;
                return true;
            }
            vec2 edge = (vec2(pixel) + toward - first) * reciprocal;
            edge = mix(edge,vec2(1e12),stationary);
            next = min(edge.x, edge.y);
        }
        cursor = max(cursor + 0.001,next);
    }
#endif
    return false;
}

// Follow actual world triangles first, including the player and tinted
// glass. At the finite capture boundary query visible world depth on the
// same ray. Only an air ray can terminate on the sky environment.
vec3 riverTraceScene(sampler2D scene, vec3 origin, vec3 ray, float exposure, bool inWater, vec3 scatter
#ifdef WATER_REFLECTION_PASS
                     , float footprint
#endif
) {
    vec3 worldRay = normalize(mat3(gbufferModelViewInverse) * ray);
    vec3 localOrigin = viewToWorld(origin) + fract(cameraPosition);
    float travelled = 0.0;
    vec3 sum = vec3(0.0);
    vec3 through = vec3(1.0);
    float pixelAngle = 2.0 * abs(gbufferProjectionInverse[1][1]) / viewHeight;
    for (int layer = 0; layer < 4; ++layer) {
        float begin = travelled + 0.006;
        RtHit hit;
        if (begin >= 64.0 || rtFirstHit(localOrigin + worldRay * begin, worldRay, 64.0 - begin, hit) != RT_HIT) break;
        float segment = hit.distance + 0.006;
        travelled += segment;
        vec3 point = localOrigin + worldRay * travelled;
        vec3 radiance;
        ivec2 pixel;
        bool player = (rtTriangles[hit.triangle].flags & rtPlayerBit) != 0u;
        if (!hit.glass && !player && riverVisibleHit(origin + ray * travelled, mat3(gbufferModelView) * hit.normal, pixel)) {
#ifdef WATER_REFLECTION_PASS
            radiance = riverFilteredReceiver(scene,origin + ray * travelled,origin,ray,pixel);
#else
            radiance = texelFetch(scene,pixel,0).rgb;
#endif
        } else {
            rtFilterMirrorTexel(hit,worldRay,(length(origin) + travelled) * pixelAngle * float(RT_OPTICS_STRIDE));
            radiance = rtWaterMirrorOutgoing(hit,point,shadowtex0);
        }
        if (inWater) {
            vec3 transmit = riverVolume(vec3(1.0),vec3(0.0),segment);
            sum += through * riverVolume(vec3(0.0),scatter,segment);
            through *= transmit;
        }
        if (!hit.glass) return sum + through * radiance;
        float grazing = 1.0 - clamp(dot(-worldRay,hit.normal),0.0,1.0);
        float fresnel = 0.04 + 0.96 * grazing*grazing*grazing*grazing*grazing;
        sum += through * fresnel * radiance;
        through *= (1.0 - fresnel) * rtInterfaceTransfer(hit, worldRay);
    }
    ivec2 pixel;
    float remaining;
    float coverage;
    float edgeFootprint = 0.0;
#ifdef WATER_REFLECTION_PASS
    if (travelled == 0.0) edgeFootprint = footprint;
#endif
    if (riverScreenHit(origin + ray * (travelled + 0.006), ray, edgeFootprint, pixel, remaining, coverage)) {
#ifdef WATER_REFLECTION_PASS
        vec3 endpoint = origin + ray * (travelled + 0.006 + remaining);
        vec3 colour = riverFilteredReceiver(scene,endpoint,origin,ray,pixel);
        if (coverage < 1.0) {
            vec3 sky = waterEnvironment(viewToAbsoluteWorld(origin), worldRay, exposure, false);
            return sum + through * mix(sky, colour, coverage);
        }
#else
        vec3 colour = texelFetch(scene,pixel,0).rgb;
#endif
        return sum + through * (inWater ? riverVolume(colour,scatter,remaining) : colour);
    }
    if (inWater) return sum + through * riverVolume(vec3(0.0),scatter,512.0);
    bool celestial = isEyeInWater == 1;
#ifdef GLASS_REFLECTION_PASS
    // Polished glass sees the solar and lunar discs directly when its
    // reflected ray leaves the scene. Native foreground hits already returned.
    celestial = true;
#endif
    return sum + through * waterEnvironment(viewToAbsoluteWorld(origin),worldRay,exposure,celestial);
}
#endif
