// Iris exposes the block's own emission level in at_midBlock.w. Sample the
// sprite in its native atlas bounds. LabPBR reserves alpha 255 for no emission.
#include "/lib/rt/world_register.glsl"
#include "/lib/material/glass.glsl"
uniform sampler2D specular;
uniform int rtEmitterSamples;
void rtCaptureMaterial(vec3 centre, int id, float nativeLevel, vec2 spriteCentre,
                       vec2 halfUv, vec3 tint, float skyLevel, out float level,
                       out uint emitterSlot, out vec2 emittingUv, out uint radiantRank) {
    level = 0.0;
    emitterSlot = wlSourceCount;
    emittingUv = vec2(-1.0);
    radiantRank = 0u;
    if (!isTerrainStage()) return;
    ivec3 cell = ivec3(floor(centre + 0.001)) - lpvOrigin(cameraPosition);
    bool nearCell = lpvInside(cell);
    // Native lava retains its visible material emission. Only its original
    // vanilla source level enters the inexpensive lava volume.
    if (rtSimpleLavaBlock(id)) {
        level = nativeLevel;
        if (nearCell && nativeLevel > 0.0)
            atomicMax(rtNativeCells[lpvIndex(cell)], RT_NATIVE_LAVA_BIT | (uint(round(nativeLevel)) << 24u));
        return;
    }
    vec3 lit = vec3(0.0);
    float peak = 0.0;
    float strongest = 0.0;
    vec2 weightedUv = vec2(0.0);
    float radiatingWeight = 0.0;
    float brightestPatch = 0.0;
    // Point samples preserve the reserved alpha value across mask boundaries.
    // Sample sprite interiors so transparent margins and torch handles do not
    // determine the colour of the light.
    vec2 spritePixels = max(2.0 * halfUv * vec2(textureSize(specular, 0)), vec2(1.0));
    float meanMask = textureLod(specular, spriteCentre, floor(log2(min(spritePixels.x, spritePixels.y)))).a;
    bool inspectSprite = nativeLevel > 0.0 || (meanMask > 0.0 && meanMask < 0.998);
    if (!nearCell && !inspectSprite) return;
    for (int y = 0; inspectSprite && y < rtEmitterSamples; ++y) {
        for (int x = 0; x < rtEmitterSamples; ++x) {
            vec2 uv = spriteCentre + ((vec2(x, y) + 0.5) / float(rtEmitterSamples) * 2.0 - 1.0) * halfUv;
            ivec2 size = textureSize(specular, 0);
            float a = texelFetch(specular, clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1), 0).a;
            float mask = a < 0.998 ? a * (255.0 / 254.0) : 0.0;
            if (nativeLevel <= 0.0 && mask <= 0.0) continue;
            vec4 sampleColour = textureLod(gtexture, uv, 0.0);
            if (sampleColour.a < 0.1) continue;
            peak = max(peak, mask);
            vec3 rgb = sampleColour.rgb * tint;
            float brightest = max(rgb.r, max(rgb.g, rgb.b));
            float chroma = brightest - min(rgb.r, min(rgb.g, rgb.b));
            // Fire often has a clipped white core. Bright chromatic texels
            // describe its hue more reliably than the hottest single texel.
            float score = brightest * brightest * (0.015 + chroma * chroma)
                * (0.25 + 0.75 * mask);
            // Choose the luminous patch on the texture. The bright core and
            // the emissive mask dominate while transparent margins do not.
            float brightness2 = brightest * brightest;
            float brightness4 = brightness2 * brightness2;
            // Hue extraction can favour a saturated stem. Use the brightness
            // and emission mask to rank physical positions independently.
            float radiant = mask > 0.0 ? mask * mask * (1.0 + brightness2)
                                       : brightness4 * brightness4;
            brightestPatch = max(brightestPatch, radiant);
            weightedUv += uv * radiant;
            radiatingWeight += radiant;
            if (score > strongest) {
                strongest = score;
                lit = rgb;
            }
        }
    }
    level = nativeLevel > 0.0 ? nativeLevel : round(15.0 * peak);
    uint material;
    if (level > 0.0) {
        if (strongest == 0.0) {
            vec3 base = textureLod(gtexture, spriteCentre, 1.0).rgb * tint;
            lit = dot(base, base) > 0.001 ? base : vec3(1.0);
        }
        vec3 hue = lit / max(0.001, max(lit.r, max(lit.g, lit.b)));
        material = lpvPackMaterial(hue, LPV_EMITTER, int(level), false);
    } else if (id == 100 || id == 106 || glassBlock(id) || (id >= 200 && id < 300)) {
        // The near cell guides occupancy. Its submitted triangles supply RGB.
        material = lpvPackMaterial(vec3(0.0), LPV_GLASS, 0, false);
    } else {
        material = lpvPackMaterial(vec3(0.0), LPV_SOLID, int(round(skyLevel * 15.0)), true);
    }
    if (level > 0.0) {
        uint rank = uint(clamp(round(4096.0 * strongest), 1.0, 255.0));
        if (radiatingWeight > 0.000001) {
            emittingUv = weightedUv / radiatingWeight;
            radiantRank = uint(clamp(round(brightestPatch * 32767.0), 1.0, 65534.0));
        }
        emitterSlot = wlRegisterSource(ivec3(floor(centre + 0.001)), uint(level), (rank << 24u) | (material & 0xffffffu), vec3(0.5) - at_midBlock.xyz / 64.0);
    }
    if (!nearCell) return;
    int index = lpvIndex(cell);
    atomicMax(rtNativeCells[index], material);
    if (level > 0.0) {
        uint rank = uint(clamp(round(4096.0 * strongest), 1.0, 255.0));
        atomicMax(rtEmissionTints[index], (rank << 24u) | (material & 0xffffffu));
        atomicMax(rtNativePeak, uint(nativeLevel));
        atomicMax(rtMaterialPeak, uint(level));
        atomicAdd(rtLitVertices, 1u);
    }
}
