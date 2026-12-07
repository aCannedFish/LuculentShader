# 来源

## 月面

`shaders/textures/sky-noise.png` 的月面区域由 NASA Scientific Visualization Studio 的 CGI Moon Kit 月球颜色图缩小为 512×256 后打包。原作者为 Ernie Wright，数据来自 Lunar Reconnaissance Orbiter 的 LROC。项目使用的原始文件为 `lroc_color_2k.jpg`，不对其宣称额外的科研精度。

- [CGI Moon Kit](https://svs.gsfc.nasa.gov/4720/)
- [原始文件](https://svs.gsfc.nasa.gov/vis/a000000/a004700/a004720/lroc_color_2k.jpg)
- [NASA SVS 使用条件](https://svs.gsfc.nasa.gov/help/)

NASA SVS 说明未另行标注的内容属于公共领域，可下载、使用和再分发。月面数据按其来源条件使用，不作为项目原创 MIT 代码的一部分重新授权。项目与 NASA 不存在背书或合作关系。图集中的云噪声由项目程序确定性生成。

## 接口

实现与配置参考以下接口及算法资料：

- [OptiFine Shader 接口](https://github.com/sp614x/optifine/blob/master/OptiFineDoc/doc/shaders.txt)
- [LabPBR 1.3 材质标准](https://github.com/shaderLABS/LabPBR/wiki)
- [Filament 透射与吸收材质](https://google.github.io/filament/main/materials.html)
- [SIGGRAPH 2016 实时体积云](https://advances.realtimerendering.com/s2016/)
- [NVIDIA FXAA 算法说明](https://developer.download.nvidia.com/assets/gamedev/files/sdk/11/FXAA_WhitePaper.pdf)：参考显示空间边缘检测、端点搜索和子像素重建方法。
- [SIGGRAPH 2014 实时渲染课程](https://www.advances.realtimerendering.com/s2014/index.html)：参考时域抗锯齿的 HDR 累积、重投影、历史拒绝和后处理顺序；本项目的实现独立编写。
- [Iris 缓冲保留接口](https://shaders.properties/current/reference/constants/buffer_clear/)：参考持久颜色附件及下一帧历史的接口约定。
- [Iris 区块渐入接口](https://shaders.properties/current/reference/attributes/mc_chunkfade/)：从加载器读取新区块的原生渐入进度。
- [Iris 世界与天气接口](https://shaders.properties/current/reference/uniforms/world/)及[几何通道接口](https://shaders.properties/current/reference/programs/gbuffers/)：接入原生闪电位置及电弧几何，体积照明与 HDR 扩散独立实现。
- [Complementary Reimagined](https://github.com/ComplementaryDevelopment/ComplementaryReimagined)：对照本机 r5.5.1 的重投影、邻域裁切和天空边界融合思路；算法独立适配，未引入其材质或美术资产。
- [Photon](https://github.com/sixthsurge/photon)：对照本机源码的打包 Bloom 降采样、圆盘景深和运动模糊组织，保留本项目的颜色、深度与历史接口。
- Derivative Main d24.4.14（本机安装包）：参考体积雾的高度衰减、三维密度团和透射率积分思路，独立适配至现有体积管线；不分发其源码或美术资产。
- [Iris Shader 教程](https://tt432.github.io/iris-shader-tutorial/)：参考水体通道分工、屏幕空间反射与后处理组织。
- [BSL Shaders](https://capttatsu.com/bslshaders/)（CaptTatsu）的 Standard v7.0p1 提供水面波纹、视差、屏幕步进、细化和边缘混合的参考。Luculent 独立适配这些算法，也参考了 BSL 的快速 FXAA。[使用条款](https://www.curseforge.com/minecraft/shaders/bsl-shaders#description)
- [Iris 1.21.11 默认噪声纹理](https://github.com/IrisShaders/Iris/blob/1.21.11/common/src/main/java/net/irisshaders/iris/targets/backed/NativeImageBackedNoiseTexture.java#L18-L51)的红通道使用独立生成的数据复现，作为水波输入。
- [GPU Gems 3 空间划分](https://developer.nvidia.com/gpugems/gpugems3/part-v-physics-simulation/chapter-32-broad-phase-collision-detection-cuda)：参考保守候选索引与精确几何检查的分工。
- [Narkowicz 的 ACES 曲线拟合](https://knarkowicz.wordpress.com/2016/01/06/aces-filmic-tone-mapping-curve/)：保留其简化拟合系数，仅映射亮度并加入本项目的色域约束。原作者允许按 CC0 或 MIT 使用该拟合。

上述项目和资料维持各自的著作权与许可。本项目未将 Minecraft、OptiFine 或用户存档纳入源代码及发布包。

## 世界光追

Luculent RT 的实现依据以下公开资料独立编写。

- [Iris 发光属性](https://shaders.properties/current/reference/attributes/at_midblock/) 与 [SSBO 接口](https://shaders.properties/current/reference/buffers/ssbo/)。
- [Amanatides 与 Woo，A Fast Voxel Traversal Algorithm for Ray Tracing](https://www.eecs.yorku.ca/~amana/research/grid.pdf)，用于网格遍历。
- [Majercik 等，Dynamic Diffuse Global Illumination with Ray-Traced Irradiance Fields](https://jcgt.org/published/0008/02/01/paper.pdf)，用于方向探针与遮挡距离插值。
- [Unreal Engine Lumen](https://dev.epicgames.com/documentation/en-us/unreal-engine/lumen-technical-details-in-unreal-engine) 与 [Godot SDFGI](https://docs.godotengine.org/en/stable/tutorials/3d/global_illumination/using_sdfgi.html)，用于比较世界场景表示、更新范围与屏幕追踪。
- [voxel-base](https://github.com/gri573/voxel-base)、[Rethinking Voxels](https://github.com/gri573/rethinking-voxels) 与 [Photon](https://github.com/sixthsurge/photon)，用于比较 Minecraft 原生几何捕获、射线可见性和体素彩光传播。
- [RTX Remix 光照](https://docs.omniverse.nvidia.com/kit/docs/rtx_remix/latest/docs/runtimeinterface/renderingtab/remix-runtimeinterface-rendering-lighting.html)与[降噪](https://docs.omniverse.nvidia.com/kit/docs/rtx_remix/latest/docs/runtimeinterface/renderingtab/remix-runtimeinterface-rendering-denoising.html)，用于对照面积光源、遮挡和时域稳定性。
- [SEUS PTGI](https://www.sonicether.com/seus/) 与 [Complementary Reimagined](https://github.com/ComplementaryDevelopment/ComplementaryReimagined)，用于比较屏外光照、时域累积和色调映射。

- [Kappa Shader](https://modrinth.com/shader/kappa-shader)，用于对照当前可见受光面请求和间接光采样预算。
- [RTXDI 实现说明](https://github.com/NVIDIA-RTX/RTXDI/blob/main/Doc/Integration.md) 与 [NVIDIA 光追实践](https://developer.nvidia.com/blog/best-practices-using-nvidia-rtx-ray-tracing/)，用于对照世界光源分组、时域复用和邻近线程的访问局部性。
