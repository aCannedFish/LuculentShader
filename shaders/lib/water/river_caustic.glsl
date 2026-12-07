#ifndef LUCULENT_RIVER_CAUSTIC
#define LUCULENT_RIVER_CAUSTIC
#include "/lib/water_plant_surface.glsl"
#include "/lib/water/window_medium_grid.glsl"
#if SIMPLE_DIMENSION == 0 && COLOURED_VOLUME_SIZE == 64 && (ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0)
#include "/lib/rt/native_cells.glsl"
#include "/lib/rt/scene.glsl"
#endif

// The long axis of a bed pixel grows at grazing angles. An isotropic filter
// with that width suppresses wave frequencies the raster cannot resolve.
float riverBedFootprint(vec3 position) {
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * position);
    float angularPixel = 2.0 * abs(gbufferProjectionInverse[1][1]) / max(viewHeight, 1.0);
    return max(0.001, length(position) * angularPixel / max(abs(ray.y), 0.12));
}

// Only a native water surface at the predicted entry height can admit the
// beam. Interpolate coverage near the shore without borrowing a different
// water level from a neighbouring column.
float riverEntryCoverage(vec2 point, float height) {
    int row = imageSize(colorimg5).y - 1;
    if (imageLoad(colorimg5, ivec2(25, row)).r != uint(frameCounter) + 1u) return 0.0;
    vec2 first = floor(point - 0.5);
    vec2 part = fract(point - 0.5);
    float coverage = 0.0;
    for (int i = 0; i < 4; ++i) {
        vec2 corner = vec2(i & 1, i >> 1);
        int id = waterPlantColumn(first + corner + 0.5);
        if (id < 0) continue;
        uint depth = imageLoad(colorimg5, waterPlantAddress(id)).r;
        if (depth == 0u) continue;
        float level = uintBitsToFloat(depth) - 4096.0;
        vec2 w = mix(1.0 - part, part, corner);
        coverage += w.x * w.y * (1.0 - smoothstep(0.04, 0.25, abs(level - height)));
    }
    return coverage;
}

const uint riverWaterOccupancyUnknown = 0u;
const uint riverWaterOccupancyOpen = 1u;
const uint riverWaterOccupancySolid = 2u;

// The 64 x 32 x 64 LPV and water atlas share their floor-camera origin.
// In this capture LPV_GLASS is also the native non-solid water class.
uint riverNativeTopOccupancy(ivec3 cell) {
#if SIMPLE_DIMENSION == 0 && COLOURED_VOLUME_SIZE == 64 && (ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0)
    if (rtFrame == uint(frameCounter) + 1u) {
        uint material = rtNativeCells[lpvIndex(cell)];
        if (lpvOpaque(material)) return riverWaterOccupancySolid;
        if (lpvKind(material) == LPV_GLASS) return riverWaterOccupancyOpen;
    }
#endif
    return riverWaterOccupancyUnknown;
}

// Only two complementary corner votes on the same near-flat owner layer can
// establish a water height for the entire native column.
bool riverNativeWaterTop(ivec3 cell, out float height) {
    height = 0.0;
    if (!wmInside(cell)) return false;
    int column = wmColumn(cell);
    uint record = imageLoad(colorimg5, waterPlantAddress(wmWaterTop(column))).r;
    if ((record & wmWaterFlatBit) == 0u) return false;
    int ownerHeight = wmWaterOwnerHeight(record);
    if (ownerHeight < 0 || ownerHeight >= wmShape.y) return false;
    cell.y = ownerHeight;
    uint votes = imageLoad(colorimg5, waterPlantAddress(wmSlot(cell))).r;
    if (!wmFullFace(votes >> wmWaterFlatVoteShift)) return false;
    uint minimum = imageLoad(colorimg5, waterPlantAddress(wmWaterTopMinimum(column))).r;
    if ((minimum & wmWaterFlatBit) == 0u || wmWaterOwnerHeight(minimum) != ownerHeight) return false;
    uint lower = wmWaterFractionMask - (minimum & wmWaterFractionMask);
    uint upper = record & wmWaterFractionMask;
    if (upper < lower || upper - lower > 20u) return false;
    if (riverNativeTopOccupancy(cell) != riverWaterOccupancyOpen) return false;
    float whole = float(ownerHeight - wmShape.y / 2);
    float fraction = float(upper + lower) / (2.0 * float(wmWaterFractionMask));
    height = whole + fraction - fract(cameraPosition.y);
    return true;
}

// A solar ray can enter on the other side of a step. Use that surface only
// when projecting with its depth returns to the same measured water plane.
bool riverNativeCausticDepth(vec3 receiver, vec3 down, out float depth) {
    depth = 0.0;
    vec3 cameraFraction = fract(cameraPosition);
    float receiverTop;
    if (!riverNativeWaterTop(wmCell(receiver + cameraFraction), receiverTop)) return false;
    depth = receiverTop - receiver.y;
    if (depth <= 0.025 || depth > 8.0) return false;
    vec2 displacement = down.xz / -down.y;
    vec2 entry = receiver.xz - displacement * depth;
    float entryTop;
    if (riverNativeWaterTop(wmCell(vec3(entry.x, receiverTop, entry.y) + cameraFraction), entryTop)) {
        float inletDepth = entryTop - receiver.y;
        if (inletDepth > 0.025 && inletDepth <= 8.0 && abs(entryTop - receiverTop) > 0.04) {
            vec2 corrected = receiver.xz - displacement * inletDepth;
            float correctedTop;
            if (riverNativeWaterTop(wmCell(vec3(corrected.x, entryTop, corrected.y) + cameraFraction), correctedTop)
                && abs(correctedTop - entryTop) <= 0.04) {
                depth = inletDepth;
            }
        }
    }
    return true;
}

// Use the atlas only when it positively establishes a different water plane
// or an exterior neighbour of a drawn water side. Missing data stays unknown.
float riverNativeEntrySupport(vec3 inlet) {
    vec3 local = inlet + fract(cameraPosition);
    ivec3 cell = wmCell(local);
    float surface;
    if (riverNativeWaterTop(cell, surface)) {
        return 1.0 - smoothstep(0.04, 0.25, abs(surface - inlet.y));
    }
    cell = wmCell(local - vec3(0.0, 0.1, 0.0));
    if (!wmInside(cell)) return 1.0;
    uint dry = imageLoad(colorimg5, waterPlantAddress(wmDryMask(cell))).r;
    if ((dry & (1u << uint(cell.y))) == 0u) return 1.0;
    uint faces = imageLoad(colorimg5, waterPlantAddress(wmSlot(cell))).r;
    return (faces & 0xffffff0u) != 0u ? 1.0 : 0.0;
}

// Test the actual sun-facing entry and an interior point. The second shadow
// lookup keeps extended walls from painting caustics into the sheltered bed.
float riverCausticShadow(vec3 relative) {
#if ENABLE_SHADOWS == 0
    return 1.0;
#else
    vec4 clip = shadowProjection * shadowModelView * vec4(relative, 1.0);
    vec3 coord = distortShadow(clip.xyz / max(clip.w, EPSILON)) * 0.5 + 0.5;
    if (any(lessThan(coord, vec3(0.0))) || any(greaterThan(coord, vec3(1.0)))) return 0.0;
    return filteredShadowVisibility(shadowtex1, coord.xy, coord.z - 0.00017);
#endif
}

// Invert the near-flat sunlight mapping once from its planar solution.
// The analytic derivative accounts for oblique compression along the sun's
// azimuth. The determinant gives the density of energy reaching the bed.
float riverCaustic(vec3 receiver, float depth, float footprint) {
#if SIMPLE_DIMENSION == 0 && ENABLE_WATER_WAVES == 1
    if (WATER_CAUSTICS_STRENGTH <= 0.0 || footprint >= 1.0) return 1.0;
    vec3 sun = normalize(mat3(gbufferModelViewInverse) * sunPosition);
    float sunlight = smoothstep(0.10, 0.30, sun.y) * (1.0 - weatherRainAmount());
    if (sunlight <= 0.001) return 1.0;
    float eta = 1.0 / 1.333;
    vec3 down = refract(-sun, vec3(0.0, 1.0, 0.0), eta);
    bool submerged = isEyeInWater == 1;
    bool nativeEntry = false;
    if (submerged) {
        int row = imageSize(colorimg5).y - 1;
        if (imageLoad(colorimg5, ivec2(25, row)).r == uint(frameCounter) + 1u) {
            float nativeDepth;
            nativeEntry = riverNativeCausticDepth(receiver, down, nativeDepth);
            if (nativeEntry) depth = nativeDepth;
        }
    }
    if (depth <= 0.025) return 1.0;
    float vertical = -down.y;
    float path = depth / vertical;
    float strength = sunlight * exp(-0.14 * path) * (1.0 - smoothstep(0.45, 1.0, footprint));
    if (strength < 0.001) return 1.0;

    vec2 entry = receiver.xz - down.xz * path;
    vec2 waveOrigin = mod(cameraPosition.xz, 1024.0);
    float width = max(footprint, 0.025 * path);
    vec2 slope;
    vec3 curvature;
    float focus = path * (vertical - eta * sun.y);
    vec2 azimuth = eta * sun.xz / vertical;
    mat2 stretch = mat2(1.0) + outerProduct(azimuth, azimuth);
    riverWaveField(waveOrigin + entry, frameTimeCounter, width, slope, curvature);
    mat2 hessian = mat2(curvature.x, curvature.y, curvature.y, curvature.z);
    mat2 gradient = mat2(1.0) + focus * stretch * hessian;
    float scale = determinant(gradient);
    // Close to a fold no single inverse branch is reliable. Back off toward
    // the planar entry and retain the existing bounded caustic contrast.
    vec2 displacement = focus * (stretch * slope);
    vec2 correction = scale > 0.5 ? inverse(gradient) * displacement : displacement;
    correction *= min(1.0, 0.28 / max(length(correction), 0.001));
    entry -= correction;
    riverWaveField(waveOrigin + entry, frameTimeCounter, width, slope, curvature);
    hessian = mat2(curvature.x, curvature.y, curvature.y, curvature.z);
    float density = determinant(mat2(1.0) + focus * stretch * hessian);
    float gain = clamp(1.0 / max(abs(density), 0.45), 0.65, 1.65);

    vec3 inlet = vec3(entry.x, receiver.y + depth, entry.y);
    float support = submerged ? (nativeEntry ? riverNativeEntrySupport(inlet) : 1.0)
        : riverEntryCoverage(cameraPosition.xz + entry, cameraPosition.y + inlet.y);
    if (support <= 0.001) return 1.0;
    float visibility = riverCausticShadow(inlet + vec3(0.0, 0.015, 0.0));
    visibility *= riverCausticShadow(mix(receiver, inlet, 0.25));
    return 1.0 + (gain - 1.0) * strength * support * visibility * WATER_CAUSTICS_STRENGTH;
#else
    return 1.0;
#endif
}
#endif
