#define WL_RAW_SHADOW_WRITE
#include "/lib/material/glass.glsl"
#include "/lib/material/native_lava.glsl"
// Pass native caster attributes to the RT scene capture and shadow rasterizer.
#define vTexCoord gTexCoord
#define vColor gColor
#define vShadowPosition gShadowPosition
#define vCasterNormal gCasterNormal
#define vCasterLight gCasterLight
#define vCaster gCaster

/* Shadow vertices atomically publish a compact material per block. Priority is
 * deterministic: emitters, opaque geometry, then transmission. The second
 * fixed-size C5 image is detached from all raster attachments. Native shadow
 * drawing therefore cannot overwrite it, and front-end water data uses C9.
 */
#ifndef SIMPLE_CONVENTIONAL_VOXEL_GLSL
#define SIMPLE_CONVENTIONAL_VOXEL_GLSL
// Capture near-field material and native geometry votes for probe visibility.
#include "/lib/rt/native_cells.glsl"

#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
// 任一原生模型顶点不在立方体角点时，整格遮挡证据即失效；partial投票优先。
// 使用实际几何属性，资源包改变模型后无需按方块名称维护分类表。
void lpvCaptureGeometry(vec3 centre, vec3 midBlock) {
    if (!isTerrainStage()) return;
    ivec3 cell = ivec3(floor(centre + 0.001)) - lpvOrigin(cameraPosition);
    if (!lpvInside(cell)) return;
    bool corner = all(lessThan(abs(abs(midBlock) - vec3(32.0)), vec3(0.1)));
    ivec3 shape = lpvShape();
    int index = lpvIndex(cell) + shape.x * shape.y * shape.z;
    int width = imageSize(colorimg5).x;
    imageAtomicMax(colorimg5, ivec2(index % width, index / width), corner ? 1u : 2u);
}

uint lpvPackMaterial(vec3 colour, uint kind, int emission, bool solid) {
    uvec3 rgb = uvec3(round(clamp(colour, 0.0, 1.0) * 255.0));
    return (kind << 30u) | (uint(emission) << 24u) | (uint(solid) << 28u)
        | rgb.r | (rgb.g << 8u) | (rgb.b << 16u);
}

#endif
#endif

uniform sampler2D gtexture;
in vec2 mc_midTexCoord;
#define SIMPLE_VARYING out

in vec3 vaPosition;
in vec4 vaColor;
in vec3 vaNormal;
in vec2 vaUV0;
in ivec2 vaUV2;
#include "/lib/core/vertex_input.glsl"
uniform mat4 modelViewMatrix;
uniform mat4 projectionMatrix;
uniform mat3 normalMatrix;
in vec3 mc_Entity;

/*
================================================================================
 shadow.vsh —— 阴影贴图顶点着色器
================================================================================
 这个程序【不渲染任何颜色】，它只做一件事：
 站在太阳的位置，把整个世界的深度信息烤进一张贴图。

 渲染过程：
   1. OptiFine 把场景里所有会投影的几何体重新送一遍进来；
   2. modelViewMatrix 把当前区块/实体从模型空间转到阴影视图空间，
      projectionMatrix 再投影；
   3. 施加和 gbuffers 完全一样的畸变；
   4. GPU 自动把深度写进 shadowMap。

 和 gbuffers_terrain.vsh 对照着看会发现：公式一模一样，
 只是把 gbufferModelView/gbufferProjection 换成了 shadow 系列。
 这正是"阴影贴图 = 从光源视角再渲染一遍"的字面含义。

 注意这里【没有】gbufferModelViewInverse：阴影绘制时的内置矩阵
 已经包含了当前几何体的变换，无须重新还原玩家视图空间坐标。

 调试技巧：把 settings.glsl 里 shadowDistance 调小到 32，
 就能在游戏里看清阴影贴图的覆盖范围 —— 超出范围的地方没有阴影。
================================================================================
*/

/* 全局渲染设置。集中定义加载器常量、缓冲格式和可调宏；各程序共享同一组默认值。
 * 游戏内选项由 shaders.properties 分组，用户选择由加载器保存。
 */
#include "/settings.glsl"

/* 加载器输入声明。集中定义相机、时间、天气、光照、深度与视图/阴影矩阵 uniform。
 */
#include "/lib/uniforms.glsl"

/*
================================================================================
 lib/common.glsl —— 通用常量与数学工具
================================================================================
 这里只放"纯函数"：不声明 uniform、不声明 SIMPLE_VARYING、不读写纹理。
 因此这个文件可以被顶点着色器和片元着色器同时安全地 include。

 命名约定（整个项目统一遵守）：
   - 变量、函数：lowerCamelCase
   - 宏（#define）：UPPER_SNAKE_CASE
   - 顶点属性：GLSL 120 兼容程序使用 gl_* 内置属性
   - uniform：不加前缀，直接用 OptiFine 提供的名字
   - SIMPLE_VARYING：v 开头
   - 材质/枚举：MAT_ 开头
================================================================================
*/
#include "/lib/core/common.glsl"

/* 坐标变换。统一视图、相机相对世界、绝对世界、投影和阴影空间的转换约定。
 */
#include "/lib/core/space_forward.glsl"

/*
 * 植被顶点风摆。地形和阴影共用世界坐标、时间、分类与位移函数。
 * 叶片采用连续空间场以保持相邻方块接缝；草/花/作物以根部为固定支点。
 * 两格植物的上下部分使用同一根部、相位和高度曲线。
 */
#include "/lib/core/foliage_wind.glsl"

// 植被只对已映射的方块生效，实体和普通方块保留原来的位置。

in vec4 at_midBlock;
flat out float gRtEmission;
flat out uint gEmitterSlot;
flat out vec2 gEmittingUv;
flat out uint gRadiantRank;
flat out uint gEmitterCell;
flat out uint gSimpleLava;
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
#include "/lib/rt/emitters.glsl"
#endif

SIMPLE_VARYING vec2 vTexCoord;
SIMPLE_VARYING vec4 vColor;
SIMPLE_VARYING vec3 vShadowPosition;
// Surface orientation and light levels belong to the same native alpha-tested texel.
SIMPLE_VARYING vec3 vCasterNormal;
SIMPLE_VARYING vec2 vCasterLight;
// 投影体类别：0 不透明，1 发光方块，2 透光玻璃，3 水，4 薄植被。
SIMPLE_VARYING float vCaster;
SIMPLE_VARYING vec3 gNativePosition;

flat out int gViewOccluder;
flat out int gCurrentPlayer;
flat out int gPlayerItem;
#ifdef IS_IRIS
uniform int entityId;
uniform int currentRenderedItemId;
uniform int heldItemId;
uniform int heldItemId2;
#endif
flat out ivec3 gWindowMediumOwner;

void main() {
    gCurrentPlayer = int(isActorStage() && entityId == 105);
    gPlayerItem = 0;
#ifdef IS_IRIS
    gPlayerItem = int(currentRenderedItemId > 0 &&
        (currentRenderedItemId == heldItemId || currentRenderedItemId == heldItemId2));
#endif
    int nativeMaterial = int(round(mc_Entity.x));
    gSimpleLava = uint(isTerrainStage() && rtSimpleLavaBlock(nativeMaterial));
    gViewOccluder = int(isOpaqueTerrainStage() && !isCutoutTerrainStage());
#if ENABLE_CHUNK_TRANSITION == 1 && defined(IRIS_FEATURE_FADE_VARIABLE)
    if (mc_chunkFade >= 0.0 && mc_chunkFade < 1.0) gViewOccluder = 0;
#endif
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
    vec3 lpvCentre = (shadowModelViewInverse * modelViewMatrix
        * vec4(vaPosition + nativeModelOffset(), 1.0)).xyz + cameraPosition + at_midBlock.xyz / 64.0;
    lpvCaptureGeometry(lpvCentre, at_midBlock.xyz);
    rtCaptureMaterial(lpvCentre, nativeMaterial, clamp(at_midBlock.w, 0.0, 15.0),
        mc_midTexCoord, abs(vaUV0 - mc_midTexCoord), vaColor.rgb,
        clamp(float(vaUV2.y) / 240.0, 0.0, 1.0), gRtEmission, gEmitterSlot, gEmittingUv, gRadiantRank);
    gEmitterCell = gSimpleLava == 0u && gRtEmission > 0.0 ? wlKey(ivec3(floor(lpvCentre + 0.001))) : 0u;
#else
    gRtEmission = 0.0;
    gEmitterCell = 0u;
    gEmitterSlot = 0xffffffffu;
    gEmittingUv = vec2(-1.0);
    gRadiantRank = 0u;
#endif

    float alias = mc_Entity.x == 106.0 ? 100.0 : rtLegacyEmissiveAlias(mc_Entity.x);
    vec2 legacyEntity = vec2(alias, mc_Entity.y);
    // 1. 世界空间 -> 太阳的裁剪空间
    vec3 position = vec4(vaPosition + nativeModelOffset(), 1.0).xyz;
    // A real glass face carries its block ID into both the triangle capture
    // and the shadow-map draw. All other casters retain their category tag.
    vCaster = glassBlock(nativeMaterial) ? float(nativeMaterial)
            : abs(legacyEntity.x - 101.0) < 0.5 || abs(legacyEntity.x - 102.0) < 0.5 ? 1.0
            : abs(legacyEntity.x - 100.0) < 0.5 ? 3.0
            : hasFoliageWind(legacyEntity.x) ? 4.0 : 0.0;
    if (hasFoliageWind(legacyEntity.x)) {
        vec3 shadowViewPosition = (modelViewMatrix * vec4(vaPosition + nativeModelOffset(), 1.0)).xyz;
        vec3 worldPosition = (shadowModelViewInverse * vec4(shadowViewPosition, 1.0)).xyz
                           + cameraPosition;
        vec3 blockCenter = worldPosition + at_midBlock.xyz / 64.0;
        vec3 root = foliageRoot(blockCenter, legacyEntity.x);
        position += foliageWindOffset(worldPosition, root, legacyEntity.x);
    }
    vec4 shadowClipPos = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
    // 保留原始三角形平面，片元阶段在真实阴影纹素中心重新求深度。
    vShadowPosition = shadowClipPos.xyz / shadowClipPos.w;

    // 2. 畸变。必须和 gbuffers 用的完全一致，否则采样位置会对不上。
    shadowClipPos.xyz = distortShadow(shadowClipPos.xyz);

    // 3. 交给 GPU 光栅化并写深度
    gl_Position = shadowClipPos;

    // 4. 透传贴图坐标与顶点颜色，供片元着色器做 alpha 测试
    vTexCoord = vaUV0;
    vCasterNormal = mat3(shadowModelViewInverse) * normalMatrix * vaNormal;
    // Keep coordinates relative to the camera's integer position. The
    // geometry stage receives the positions actually used by this shadow draw.
    gNativePosition = (shadowModelViewInverse * modelViewMatrix * vec4(position, 1.0)).xyz
        + fract(cameraPosition);
    vCasterLight = clamp(vec2(vaUV2) / 240.0, 0.0, 1.0);
    gWindowMediumOwner = ivec3(floor(gNativePosition + at_midBlock.xyz / 64.0));
    vColor = vaColor;
    if (vColor.a < 0.1) {
        vColor.a = 1.0;
    }
}
