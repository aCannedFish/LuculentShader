#define WL_RAW_SHADOW_WRITE
// Capture native RT geometry, emitter anchors and fluid heights before shadow rasterization.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/water_plant_surface.glsl"
layout(triangles) in;
layout(triangle_strip, max_vertices=3) out;

in vec2 gTexCoord[];
in vec4 gColor[];
in vec3 gShadowPosition[];
in vec3 gCasterNormal[];
in vec2 gCasterLight[];
in float gCaster[];
in vec3 gNativePosition[];
flat in int gViewOccluder[];
flat in int gCurrentPlayer[];
flat in int gPlayerItem[];
flat in ivec3 gWindowMediumOwner[];

out vec2 vTexCoord;
out vec4 vColor;
out vec3 vShadowPosition;
flat out float vCaster;
uniform sampler2D gtexture;
uniform vec4 spriteBounds;
uniform sampler2D gaux4;
uniform sampler2D colortex14;

// The loader forces shadow blending off, so blendFunc cannot identify glint.
// Compare the submitted texture to the engine's current glint sprites instead;
// resource-pack replacements follow the same references without hardcoded hues.
bool shadowGlintTexture(sampler2D reference) {
    ivec2 size = textureSize(gtexture, 0);
    if (any(notEqual(size, textureSize(reference, 0)))) return false;
    for (int sampleIndex = 0; sampleIndex < 16; ++sampleIndex) {
        vec2 point = fract(vec2(0.37, 0.61) + float(sampleIndex) * vec2(0.381966, 0.618034));
        ivec2 pixel = min(ivec2(point * vec2(size)), size - 1);
        if (any(notEqual(texelFetch(gtexture, pixel, 0), texelFetch(reference, pixel, 0)))) return false;
    }
    return true;
}

// Classify submerged vegetation against the lowest native water vertex in
// this triangle. Optical normal motion never moves this world-space boundary.
void capturePlantWaterSurface() {
#if SIMPLE_DIMENSION == 0
    if (isEyeInWater == 1 || abs(gCaster[0] - 3.0) > 0.1 || gCasterNormal[0].y < 0.9) return;
    vec3 centre = (gNativePosition[0] + gNativePosition[1] + gNativePosition[2]) / 3.0 + floor(cameraPosition);
    int index = waterPlantColumn(centre.xz);
    if (index < 0) return;
    float height = 1e6;
    for (int i = 0; i < 3; ++i) {
        vec3 point = gNativePosition[i] + floor(cameraPosition);
        height = min(height, point.y);
    }
    imageAtomicMax(colorimg5, waterPlantAddress(index), floatBitsToUint(height + 4096.0));
#endif
}

flat in float gRtEmission[];
#include "/lib/rt/scene.glsl"
flat in uint gEmitterCell[];
flat in uint gEmitterSlot[];
flat in vec2 gEmittingUv[];
flat in uint gRadiantRank[];
flat in uint gSimpleLava[];
#include "/lib/rt/world_geometry.glsl"
#include "/lib/rt/world_capture.glsl"
#include "/lib/rt/capture.glsl"

// Recover the bright texture point from a native triangle. The vertex stage
// passes its atomically reserved source slot, so geometry only writes bits.
void wlCaptureEmittingPoint() {
    uint slot = gEmitterSlot[0];
    if (slot >= wlSourceCount || gEmittingUv[0].x < 0.0
        || gEmitterSlot[1] != slot || gEmitterSlot[2] != slot) return;
    vec2 du = gTexCoord[1] - gTexCoord[0];
    vec2 dv = gTexCoord[2] - gTexCoord[0];
    mat2 axes = mat2(du, dv);
    if (abs(determinant(axes)) < 1e-12) return;
    vec2 uv = inverse(axes) * (gEmittingUv[0] - gTexCoord[0]);
    if (min(uv.x, uv.y) < -0.0001 || uv.x + uv.y > 1.0001) return;
    vec3 point = gNativePosition[0] + uv.x * (gNativePosition[1] - gNativePosition[0])
        + uv.y * (gNativePosition[2] - gNativePosition[0]);
    ivec3 camera = ivec3(floor(cameraPosition));
    ivec3 owner = wlPosition(gEmitterCell[0], camera + ivec3(floor(point)));
    uvec3 q = uvec3(round(clamp(point - vec3(owner - camera), 0.0, 1.0) * 31.0));
    uint anchor = (gRadiantRank[0] << 15u) | (q.z << 10u) | (q.y << 5u) | q.x;
    atomicMax(wlEmitAnchorWord(slot), anchor);
}

#include "/lib/water/window_medium_capture.glsl"

void main() {
    // Enchantment glint is a colour overlay on an existing actor surface.
    // Its SRC_COLOR/ONE blend must not replace opaque depth/material records.
    if ((isActorStage())
        && (shadowGlintTexture(gaux4) || shadowGlintTexture(colortex14))) return;
    wlCaptureEmittingPoint();
    captureWindowMedium();
    rtCaptureTriangle();
    capturePlantWaterSurface();
    for (int i = 0; i < 3; ++i) {
        gl_Position = gl_in[i].gl_Position;
        gl_PrimitiveID = gl_PrimitiveIDIn;
        vTexCoord = gTexCoord[i];
        vColor = gColor[i];
        vShadowPosition = gShadowPosition[i];
        vCaster = gCaster[i];
        EmitVertex();
    }
    EndPrimitive();
}
