#define WL_RAW_RASTER_READ
#include "/lib/surface/opaque_targets.glsl"
#define SIMPLE_VARYING in
layout(location=0) out vec4 fullOut0;
layout(location=1) out vec4 fullOut1;
layout(location=2) out vec4 fullOut2;
layout(location=3) out vec4 fullOut3;
layout(location=4) out vec4 fullOut4;


/*
================================================================================
 gbuffers_basic.fsh —— 最基础的几何体片元着色器
================================================================================
 片元着色器为每个被三角形覆盖的像素执行一次，决定这个像素最终是什么颜色。

 一个 gbuffers 片元着色器永远遵循同样的四步：
   1. 取材质颜色（贴图 × 顶点颜色）
   2. 需要的话做 alpha 测试（透明像素直接丢弃）
   3. 计算光照（阴影 + 光照贴图 + 直射光）
   4. 应用雾，写出 G-Buffer

 具体每一步的含义见下方注释；实现细节在 lib/ 里。
================================================================================
*/

// 引入片元输出工具：光照贴图采样、实体叠加色、写出 G-Buffer。
// 它内部会包含 settings / uniforms / lighting / shadow / varyings。
/*
================================================================================
 lib/fragment_output.glsl —— gbuffers 片元输出（片元着色器专用）
================================================================================
 所有 gbuffers_* 片元着色器最后都要做同一件事：
   把结果写进 3 张颜色缓冲区（MRT，多渲染目标）。

 本项目使用的缓冲区分配（改动这里之前请先想清楚，因为后处理依赖它）：

   colortex0  场景颜色
              rgb = 已经算完光照和雾的 HDR 颜色
              a   = 透明度（给 _a 半透明程序用，其它时候为 1）

   colortex1  几何缓冲区 G-Buffer
              rg = 视图空间法线的八面体编码（完整球面）
              b  = 天空光等级
              a  = 材质标记（MAT_SOLID / MAT_WATER / ...）

   colortex2  光照缓冲区
              r = 方块光等级
              g = 天空光等级
              b = 阴影系数（1 = 受光，0 = 被遮挡）
              a = 材质类别与贴图亮度，由地形阶段补写

 为什么要拆成三张而不是塞进一张？
   1. 后处理需要的信息（法线、深度）和最终颜色是两种数据，
      混在一起就没法在被泛光污染之后还还原出干净的法线；
   2. 各阶段按寿命复用附件；colortex1 使用 16 位浮点，同时承载透明阶段
      的水面参数与雨层光学深度，colortex2 保留透明颜色的 HDR 范围。

 【只应被 .fsh 引用】—— 它写入了 gl_FragData，顶点着色器里不存在。
================================================================================
*/
#include "/lib/surface/fragment_output_forward.glsl"

// 雾：按距离把颜色混合向雾色
/*
================================================================================
 lib/fog.glsl —— 大气雾 / 水下雾
================================================================================
 为什么需要雾？
   1. 它模拟大气散射：远处的物体因为中间隔着厚厚的空气，对比度下降、
      颜色被天空的颜色"洗掉"。
   2. 它藏住边界：玩家的可视距离是有限的，如果远处物体直接"刷"地消失会
      非常突兀。雾让几何体的尽头自然融入天空。

 本实现不依赖游戏的雾参数，而是自己根据视距（far）算一条曲线，
 这样在游戏里调整渲染距离时表现是一致的、可预期的。
================================================================================
*/
#include "/lib/atmosphere/fog_forward.glsl"

void main() {
#ifndef IS_IRIS
    // 兼容将原生闪电送入 basic 的加载器路径，仍只叠加电弧颜色。
    if (entityId == LIGHTNING_ENTITY_ID) {
        fullOut0 = vec4(lightningCoreRadiance(vColor.rgb), vColor.a);
        fullOut1 = vec4(0.0);
        fullOut2 = vec4(0.0);
        fullOut3 = vec4(0.0);
        fullOut4 = vec4(0.0);
        return;
    }
#endif
    /* -----------------------------------------------------------------------
     * 第一步：取材质颜色
     * basic 程序渲染的几何体没有贴图，颜色全部来自顶点颜色。
     * -------------------------------------------------------------------- */
    vec4 albedo = vColor;
    // 光照在相同的线性空间中计算；透明度保持原值。
    albedo.rgb = toLinearSpace(albedo.rgb);

    /* -----------------------------------------------------------------------
     * 第二步：alpha 测试
     * 完全透明的像素必须被丢弃，否则会占用深度缓冲、挡住后面的东西。
     * alphaTestRef 由游戏提供（对应设置里的"树叶透明"等选项）。
     * 注意 discard 会让 GPU 无法使用早期深度测试，能用 alpha 混合就别 discard，
     * 但透明几何体必须走这一步。
     * -------------------------------------------------------------------- */
    if (albedo.a < alphaTestRef) {
        discard;
    }

    /* -----------------------------------------------------------------------
     * 第三步：光照
     * -------------------------------------------------------------------- */
    vec3 normalView = vNormalView;                       // 视图空间法线
    vec2 lmCoord    = prepareLightmapCoord(vLightmapCoord); // 光照贴图坐标
    vec3 lmColor    = sampleLightmapColor(lmCoord);      // 光照贴图颜色

    // 到摄像机的距离。视图空间里摄像机在原点，所以直接取向量长度。
    // 用它来做雾，以及阴影的距离淡出。
    float viewDistance = length(vViewPos);

    // 阴影系数：1 = 受光，0 = 被遮挡
    vec3 shadow = getShadowFactor(vShadowClipPos, normalView, viewDistance);

    // 环境光 + 直射光
    vec3 color = computeLighting(albedo.rgb, normalView, lmColor, lmCoord, shadow, vViewPos);

    /* -----------------------------------------------------------------------
     * 第四步：雾 + 写出
     * -------------------------------------------------------------------- */
    color = applySurfaceFog(color, viewDistance);

    // 写入 colortex0（颜色）、colortex1（法线等）、colortex2（光照）
    writeGBuffers(color, normalView, lmCoord, shadow, MAT_SOLID, albedo.a);
}

