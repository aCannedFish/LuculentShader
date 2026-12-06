#ifndef LUCULENT_GLASS_MATERIAL
#define LUCULENT_GLASS_MATERIAL

// The ID is attached to the native mesh. Clear, tinted and stained glass
// retain their identity even where the texture is transparent or fully white.
int glassDyeIndex(int id) {
    if (id >= 120 && id < 136) return id - 120;
    if (id >= 140 && id < 156) return id - 140;
    return -1;
}

bool glassPane(int id) {
    return id == 112 || (id >= 140 && id < 156);
}

bool glassBlocksLight(int id) {
    return id == 111;
}

bool glassBlock(int id) {
    return (id >= 110 && id <= 112) || glassDyeIndex(id) >= 0;
}

// Linear RGB transmission per normal-incidence interface; Fresnel is separate.
// Calibrate the two-face throughput to the 1.21.11 base dye colours using
// T_layer = 0.07 + 0.92 * (dye/255)^1.5. The remaining neutral transmission
// keeps the darkest dyes see-through. Tinted glass separately blocks lighting.
vec3 glassTransmittance(int id) {
    const vec3 palette[16] = vec3[16](
        vec3(0.99499, 0.99499, 0.99499), // white
        vec3(0.88726, 0.62718, 0.39024), // orange
        vec3(0.77881, 0.46871, 0.88726), // magenta
        vec3(0.55022, 0.70539, 0.88726), // light_blue
        vec3(0.92355, 0.92355, 0.39024), // yellow
        vec3(0.62718, 0.85340, 0.31343), // lime
        vec3(0.95945, 0.62718, 0.74085), // pink
        vec3(0.46871, 0.46871, 0.46871), // gray
        vec3(0.70539, 0.70539, 0.70539), // light_gray
        vec3(0.46871, 0.62718, 0.70539), // cyan
        vec3(0.62718, 0.42776, 0.77881), // purple
        vec3(0.39024, 0.46871, 0.77881), // blue
        vec3(0.55022, 0.46871, 0.39024), // brown
        vec3(0.55022, 0.62718, 0.39024), // green
        vec3(0.70539, 0.39024, 0.39024), // red
        vec3(0.31343, 0.31343, 0.31343) // black
    );
    int dye = glassDyeIndex(id);
    if (dye >= 0) return palette[dye];
    if (glassBlocksLight(id)) return vec3(0.35359, 0.34763, 0.35659);
    return vec3(1.0);
}

// Both blocks and 1/8-block panes have the same rated dye transmission.
// Thickness changes a pane's image displacement; its pigment concentration
// compensates for the shorter path. A ray visiting separate native faces
// applies glassTransmittance on each one; a collapsed layer uses this value.
vec3 glassUnitTransmission(int id) {
    vec3 transmission = glassTransmittance(id);
    return transmission * transmission;
}

// Beer path multiplier inside a parallel air/glass/air slab, with n=1.5.
// Snell bounds the internal angle even at grazing external incidence.
float glassPathFactor(float incidentCosine) {
    float c = clamp(abs(incidentCosine), 0.0, 1.0);
    return inversesqrt(1.0 - (1.0 - c * c) / 2.25);
}
#endif
