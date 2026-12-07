#include "/lib/water_plant_surface.glsl"
#include "/lib/water/window_medium_grid.glsl"

// Require a real opaque first shadow receiver strictly beyond the point, on
// all four taps of the solar footprint. Open sky/missing depths and clipped
// shadow projections do not count as dry evidence.
bool wmExposedToSun(vec3 relative, float floorHeight) {
    vec3 sun = normalize(mat3(gbufferModelViewInverse)*sunPosition);
    if (sun.y<0.35 || dot(normalize(sunPosition),normalize(shadowLightPosition))<0.999) return false;
    vec4 clip=shadowProjection*shadowModelView*vec4(relative,1.0);
    vec3 depth=distortShadow(clip.xyz/clip.w)*0.5+0.5;
    if (any(lessThan(depth,vec3(0.02))) || any(greaterThan(depth,vec3(0.98)))) return false;
    ivec2 size=textureSize(shadowtex0,0);
    ivec2 a=ivec2(floor(depth.xy*vec2(size)-0.5));
    for (int i=0;i<4;++i) {
        ivec2 tap=a+ivec2(i&1,i>>1);
        float surface=texelFetch(shadowtex0,tap,0).r;
        float opaque=texelFetch(shadowtex1,tap,0).r;
        if (surface>=0.99999 || abs(opaque-surface)>0.00001 ||
            surface-depth.z<=0.00035 || texelFetch(shadowcolor0,tap,0).a<0.99) return false;
        vec2 xy=(vec2(tap)+0.5)/vec2(size)*2.0-1.0;
        vec4 light=shadowProjectionInverse*vec4(undistortShadow(xy),2.0*surface-1.0,1.0);
        vec3 observed=(shadowModelViewInverse*vec4(light.xyz/light.w,1.0)).xyz;
        if (abs(observed.y-floorHeight)>0.06) return false;
    }
    return true;
}

// Input is world-relative to the eye. +1: a directly observed wet cell,
// -1: an open dry column supported by a native lit floor and sunlight;
// 0: uncertainty, including caves, clipped regions and indirect-only light.
int windowRearMedium(vec3 relative) {
#if SIMPLE_DIMENSION == 0 && ENABLE_SHADOWS == 1
    if (isEyeInWater!=1 || imageLoad(colorimg5,ivec2(25,imageSize(colorimg5).y-1)).r!=uint(frameCounter)+1u)
        return 0;
    vec3 local = relative+fract(cameraPosition);
    ivec3 c = wmCell(local);
    if (!wmInside(c)) return 0;
    uint faces=imageLoad(colorimg5,waterPlantAddress(wmSlot(c))).r;
    vec3 f=fract(local);
    bool nonWater=(imageLoad(colorimg5,waterPlantAddress(wmDryMask(c))).r & (1u<<uint(c.y)))!=0u;
    // Competing witnesses (e.g. a model with a non-native fluid shape)
    // cancel rather than altering the previous frame's optical solution.
    if (nonWater && (faces & 0xffffff0u)!=0u) return 0;
    if (f.y<0.74) {
        if (wmFullFace(faces>>4u)) return 1;
        for(int side=0;side<4;++side) {
            float distance=side<2 ? f.x : f.z;
            if ((side & 1)!=0) distance=1.0-distance;
            if (distance<0.045 && wmFullFace(faces>>uint(8+4*side))) return 1;
        }
    }
    int column=wmColumn(c);
    if (nonWater) {
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
        ivec3 nativeCell=ivec3(floor(cameraPosition))+ivec3(floor(local))-lpvOrigin(cameraPosition);
        if (lpvInside(nativeCell) && lpvVoxel(nativeCell)==0u) return -1;
#endif
    }
    int floorY=int(imageLoad(colorimg5,waterPlantAddress(wmCellCount+column)).r)-1;
    int waterY=wmWaterOwnerHeight(imageLoad(colorimg5,waterPlantAddress(wmWaterTop(column))).r);
    if (floorY<0 || floorY>=c.y || c.y-floorY>8 || waterY>=floorY) return 0;
    ivec3 floorCell=ivec3(c.x,floorY,c.z);
    if (!wmFullFace(imageLoad(colorimg5,waterPlantAddress(wmSlot(floorCell))).r)) return 0;
    // A floor can only support the open-air test while a nearby portion of
    // the same frame's native water submission was positively observed.
    bool waterDrawn=false;
    ivec2 group=c.xz>>4;
    for (int z=-1;z<=1;++z) for (int x=-1;x<=1;++x) {
        ivec2 q=clamp(group+ivec2(x,z),ivec2(0),ivec2(3));
        waterDrawn=waterDrawn || imageLoad(colorimg5,waterPlantAddress(wmWaterGroup(q))).r!=0u;
    }
    if (!waterDrawn) return 0;
    float floorHeight=float(floorY-wmShape.y/2+1)-fract(cameraPosition.y);
    if (wmExposedToSun(relative, floorHeight)) return -1;
#endif
    return 0;
}

// Use an actual outward-facing native triangle, not the sum of slab lengths
// from C8. Unknown/missing geometry and arrivals at another front face
// cannot establish which medium begins at the back of the window.
int windowProbeRearFace(vec3 frontView, vec3 insideView, out vec3 exitView,
                        out vec3 exitNormal, out int stage) {
    exitView=frontView;
    exitNormal=vec3(0.0);
    stage=0;
    if (isEyeInWater!=1) return 0;
    vec3 ray=normalize(mat3(gbufferModelViewInverse)*insideView);
    vec3 origin=viewToWorld(frontView)+fract(cameraPosition);
    RtHit hit;
    stage=1;
    if (rtFirstHit(origin+0.008*ray,ray,2.25,hit)!=RT_HIT) return 0;
    stage=2;
    if (!hit.glass) return 0;
    RtTriangle triangle=rtTriangles[hit.triangle];
    if (!glassBlock(rtGlassMaterial(triangle.flags)) || dot(ray,cross(triangle.ab,triangle.ac))<=0.0)
        return 0;
    stage=3;
    exitView=frontView+insideView*(hit.distance+0.008);
    exitNormal=normalize(mat3(gbufferModelView)*hit.normal);
    return windowRearMedium(viewToWorld(exitView)+0.02*ray);
}
