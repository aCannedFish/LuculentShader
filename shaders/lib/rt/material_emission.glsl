#ifndef LUCULENT_RT_MATERIAL_EMISSION
#define LUCULENT_RT_MATERIAL_EMISSION
#include "/lib/rt/trace.glsl"
uniform sampler2D rtMaterialAtlas;

// Read the material at the actual terrain hit. The engine's emission level
// controls the light source; a partial LabPBR mask controls its visible surface.
float rtMaterialEmission(RtHit hit, float fallback) {
    if (hit.light.z <= 0.0) return 0.0;
    if ((rtTriangles[hit.triangle].flags & 1u) != 0u) return fallback;
    vec4 sampleValue = textureLod(rtMaterialAtlas, hit.atlasUv, 0.0);
    // Iris fills missing specular sprites with zero. Retain the established
    // native lighting response for a surface without material data.
    if (all(equal(sampleValue, vec4(0.0))) && hit.light.w == 0.0) return fallback;
    int value = int(round(sampleValue.a * 255.0));
    return value < 255 ? float(value) / 254.0 : 0.0;
}
#endif
