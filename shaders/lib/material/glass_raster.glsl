// A native window keeps its real outline. Its painted diffuse sprite does
// not describe scratches, holes, or opaque lead between neighbouring blocks.
#include "/lib/material/glass.glsl"
layout(location=5) out vec4 glassOpticalDepth;
layout(location=6) out vec4 glassFront;

void writeWindow(int id, vec3 normal, vec2 lightmap) {
    vec3 incident = normalize(vViewPos);
    normal *= dot(normal, incident) > 0.0 ? -1.0 : 1.0;
    float cosine = max(-dot(normal, incident), 0.0);
    vec4 spec = texture(specular, vTexCoord);
    float roughness = any(greaterThan(spec.rg, vec2(0.0))) ? 1.0 - spec.r : 0.06;
    float sky = clamp(lightmapLevel(lightmap.y), 0.0, 1.0);
    vec2 oct = encodeNormal(normal);
    uvec2 n = uvec2(round(oct * 1023.0));
    float phaseDepth = glassPathFactor(cosine);
    float thickness = glassPane(id) ? 0.125 : 1.0;
    // Connected coplanar faces share a slab; crossing a block-grid edge must
    // not reset its optical thickness. The mesh still clips the outer outline.
    float path = thickness * phaseDepth;
    vec3 transmission = max(glassUnitTransmission(id), vec3(0.0001));
    glassOpticalDepth = vec4(-log(transmission) * (path / thickness), path);
    uint material = uint(round(roughness * 4095.0)) | (uint(round(sky * 4095.0)) << 12u);
    glassFront = vec4(float(n.x | (n.y << 10u)), float(material), -vViewPos.z, 1.0);
    fullOut0 = vec4(0.0);
    fullOut1 = vec4(0.0);
    fullOut2 = vec4(0.0);
    fullOut3 = vec4(0.0);
    fullOut4 = vec4(0.0);
}
