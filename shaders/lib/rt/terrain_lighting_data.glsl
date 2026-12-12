#ifndef LUCULENT_TERRAIN_LIGHTING_DATA
#define LUCULENT_TERRAIN_LIGHTING_DATA

// RGB attachments use 32-bit float channels. Each metadata word occupies at
// most 24 bits and is stored as its integer value, so no NaN is written.
#include "/lib/rt/receiver_view.glsl"
const float wlTerrainTagOffset = 32.0;

bool wlDelayTerrainLight() {
    return ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0;
}

bool wlDeferTerrainLocal(vec3 position) {
    return wlDelayTerrainLight() && !wlKeepWorldLighting(position, 2.0);
}

bool wlHasTerrainLight(float tag) {
    return tag >= 40.0 && tag <= 62.0;
}

uint wlPackTerrainNormal(vec3 direction) {
    uvec2 v = uvec2(round(clamp(encodeNormal(direction), 0.0, 1.0) * 1023.0));
    return v.x | (v.y << 10u);
}
vec3 wlUnpackTerrainNormal(uint bits) {
    return decodeNormal(vec2(bits & 1023u, (bits >> 10u) & 1023u) / 1023.0);
}
uint wlTerrainQuantize(float value) {
    return uint(round(clamp(value, 0.0, 1.0) * 4095.0));
}

// Nearby terrain already evaluated its anisotropic highlights. Reuse its
// otherwise unused tangent bits for unfogged, diffuse-only reflected light.
// A square-root curve preserves low illumination in caves. Deferred local
// lights still need their tangent and are never sampled as bounce donors.
uint rtPackBounce(vec3 diffuse) {
    vec3 scale = vec3(127.0, 127.0, 63.0);
    uvec3 q = uvec3(round(sqrt(clamp(diffuse * 0.25, 0.0, 1.0)) * scale));
    return q.x | (q.y << 7u) | (q.z << 14u);
}

vec3 rtReadBounce(vec4 detail) {
    uint word = (uint(detail.x) >> 16u) | ((uint(detail.y) & 4095u) << 8u);
    vec3 rgb = vec3(word & 127u, (word >> 7u) & 127u, word >> 14u) / vec3(127.0, 127.0, 63.0);
    return 4.0 * rgb * rgb;
}

struct WlLateTerrain {
    vec3 position;
    vec3 geometric;
    vec3 normal;
    vec3 tangent;
    vec3 diffuse;
    float floorValue;
    float localAo;
};

void wlPackTerrain(WlLateTerrain p, uint tangent, out vec4 position, out vec4 detail) {
    uint plane = wlPackTerrainNormal(p.geometric);
    uint normal = wlPackTerrainNormal(p.normal);
    uint r = wlTerrainQuantize(p.diffuse.r);
    uint g = wlTerrainQuantize(p.diffuse.g);
    uint b = wlTerrainQuantize(p.diffuse.b);
    uint floorValue = wlTerrainQuantize(p.floorValue);
    uint ao = wlTerrainQuantize(p.localAo);
    position = vec4(p.position, float(plane | ((normal & 15u) << 20u)));
    detail = vec4(float((normal >> 4u) | ((tangent & 255u) << 16u)),
        float((tangent >> 8u) | (r << 12u)), float(g | (b << 12u)), float(floorValue | (ao << 12u)));
}

WlLateTerrain wlReadTerrain(vec4 position, vec4 detail) {
    uint meta = uint(position.w);
    uvec4 bits = uvec4(detail);
    WlLateTerrain p;
    p.position = position.xyz;
    p.geometric = wlUnpackTerrainNormal(meta & 0xfffffu);
    p.normal = wlUnpackTerrainNormal((bits.x & 65535u) * 16u + (meta >> 20u));
    p.tangent = wlUnpackTerrainNormal(((bits.y & 4095u) << 8u) | (bits.x >> 16u));
    p.diffuse = vec3(bits.y >> 12u, bits.z & 4095u, bits.z >> 12u) / 4095.0;
    p.floorValue = float(bits.w & 4095u) / 4095.0;
    p.localAo = float(bits.w >> 12u) / 4095.0;
    return p;
}

#endif
