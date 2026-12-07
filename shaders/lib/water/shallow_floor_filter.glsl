#ifndef LUCULENT_SHALLOW_FLOOR_FILTER
#define LUCULENT_SHALLOW_FLOOR_FILTER

#if ENABLE_TAA == 1 && DEBUG_VIEW == 0
uniform sampler2D colortex10;

// C6 has opaque coverage, face 3 (+Y) and no crease bits. Its other
// categories include translucent coverage, cutout, aquatic and billboard.
const float riverPlainFloorTag = 1.0 + 3.0 / 16.0;
const float riverFloorPlaneTolerance = 0.006;
const float riverFloorEdgeGuard = 0.006;

float riverFloorOwnerMargin(vec2 local) {
    vec2 edge = min(fract(local), 1.0 - fract(local));
    return min(edge.x, edge.y);
}

// Validate the native layer, including an opaque or translucent drawable in
// front of the actual water. The paired C6 and pre-hand depth remain intact.
bool riverFloorOpenColumn(ivec2 pixel, vec2 uv, float bedDepth, float waterDepth) {
    if (waterDepth <= 0.001 || imageLoad(colorimg1, pixel).g < 0.5
        || imageLoad(colorimg2, pixel).a > 0.001 || texelFetch(colortex10, pixel, 0).a > 0.0
        || texelFetch(depthtex1, pixel, 0).r != bedDepth) return false;
    float closest = texelFetch(depthtex0, pixel, 0).r;
    return closest >= bedDepth
        || -screenToView(uv, closest).z >= waterDepth - max(0.002, 0.0004 * waterDepth);
}

// Admit only the same original unit block and plane, through the same
// native horizontal water level. Leave the source radiance untouched.
bool riverFloorDonor(ivec2 pixel, vec2 size, vec3 bedLocal, float waterY, vec3 origin,
                    out vec3 colour, out float margin) {
    vec4 donor = texelFetch(colortex6, pixel, 0);
    if (donor.a != riverPlainFloorTag) return false;
    vec4 water = texelFetch(colortex9, pixel, 0);
    if (water.a < 0.5 || water.b <= 0.001) return false;
    float depth = texelFetch(depthtex2, pixel, 0).r;
    if (depth >= 0.999999) return false;
    vec2 uv = (vec2(pixel) + 0.5) / size;
    vec3 bedView = screenToView(uv, depth);
    if (-bedView.z <= water.b + 0.002) return false;
    vec3 local = viewToWorld(bedView) + origin;
    if (abs(local.y - bedLocal.y) >= riverFloorPlaneTolerance
        || any(notEqual(floor(local.xz), floor(bedLocal.xz)))) return false;
    margin = riverFloorOwnerMargin(local.xz);
    if (margin <= riverFloorEdgeGuard) return false;
    float surfaceY = viewToWorld(waterSurfacePosition(uv, water.b)).y;
    if (abs(surfaceY - waterY) >= riverFloorPlaneTolerance
        || !riverFloorOpenColumn(pixel, uv, depth, water.b)) return false;
    colour = donor.rgb;
    return true;
}
#endif

// A symmetric horizontal pair has at most half the radiance. Both native
// donors must agree. The real BSL mirror weight bounds the work and blend.
vec4 riverShallowFloor(ivec2 pixel, vec2 uv, vec4 bed, float depth,
                       vec3 receiver, vec3 surface, float waterDepth, float footprint, float fresnelWeight) {
#if ENABLE_TAA == 1 && DEBUG_VIEW == 0
    if (fresnelWeight >= 0.30) return vec4(0.0);
    float thickness = surface.y - receiver.y;
    if (bed.a != riverPlainFloorTag || depth >= 0.999999 || thickness <= 0.025
        || thickness >= 1.25 || footprint >= 0.30) return vec4(0.0);
    vec3 origin = fract(cameraPosition);
    vec3 local = receiver + origin;
    float margin = riverFloorOwnerMargin(local.xz);
    if (margin <= riverFloorEdgeGuard) return vec4(0.0);

    ivec2 size = textureSize(colortex6, 0);
    if (pixel.x <= 0 || pixel.x >= size.x - 1 || pixel.y < 0 || pixel.y >= size.y
        || any(notEqual(size, textureSize(colortex9, 0)))
        || any(notEqual(size, textureSize(colortex10, 0)))
        || any(notEqual(size, textureSize(depthtex0, 0)))
        || any(notEqual(size, textureSize(depthtex1, 0)))
        || any(notEqual(size, textureSize(depthtex2, 0)))
        || any(notEqual(size, imageSize(colorimg1))) || any(notEqual(size, imageSize(colorimg2)))
        || !riverFloorOpenColumn(pixel, uv, depth, waterDepth)) return vec4(0.0);

    vec3 left, right;
    float leftMargin, rightMargin;
    if (!riverFloorDonor(pixel - ivec2(1, 0), vec2(size), local, surface.y, origin, left, leftMargin))
        return vec4(0.0);
    if (!riverFloorDonor(pixel + ivec2(1, 0), vec2(size), local, surface.y, origin, right, rightMargin))
        return vec4(0.0);
    margin = min(margin, min(leftMargin, rightMargin));
    float strength = 0.5 * smoothstep(riverFloorEdgeGuard, 0.045, margin)
        * (1.0 - smoothstep(1.0, 1.25, thickness))
        * (1.0 - smoothstep(0.20, 0.30, footprint))
        * (1.0 - smoothstep(0.17, 0.30, fresnelWeight));
    return vec4(mix(bed.rgb, 0.5 * (left + right), strength), strength);
#else
    return vec4(0.0);
#endif
}

#endif
