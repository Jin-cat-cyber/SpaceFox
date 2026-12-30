# SpaceFox

面向太空场景的个人专能渲染引擎，使用 C++17、OpenGL 3.3 Core 和 GLSL 开发。项目目标不是构建通用游戏引擎，而是围绕太空场景持续打磨渲染管线、模块组织、视觉效果和调试流程。

> 演示视频：待补充 Bilibili 链接。以下为当前引擎画面截图。

## 画面预览

<table>
  <tr>
    <td align="center"><img src="sence_img/双星引力井.png" width="100%" alt="双星引力井"><br><sub>双星引力井</sub></td>
    <td align="center"><img src="sence_img/史瓦西之眼.png" width="100%" alt="史瓦西之眼"><br><sub>史瓦西之眼</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="sence_img/日冕行动1.png" width="100%" alt="日冕行动 1"><br><sub>日冕行动 1</sub></td>
    <td align="center"><img src="sence_img/日冕行动2.png" width="100%" alt="日冕行动 2"><br><sub>日冕行动 2</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="sence_img/日冕行动3.png" width="100%" alt="日冕行动 3"><br><sub>日冕行动 3</sub></td>
    <td align="center"><img src="sence_img/日冕行动4.png" width="100%" alt="日冕行动 4"><br><sub>日冕行动 4</sub></td>
  </tr>
</table>

## 功能概览

- Forward / Deferred 混合渲染：小行星使用 G-Buffer、SSAO 和延迟光照；行星、大气、星环与飞船使用前向 PBR。
- 光照与后处理：立方体阴影、IBL、HDR、Bloom / BloomMip、SMAA、Tone Mapping、镜头光晕。
- 程序化恒星：基于噪声与分形布朗运动生成黑子、耀斑、日冕和辉光，并分层渲染。
- 折跃效果：统一时间线驱动的多阶段效果，包含外壳、幽灵、线框、光柱、冲击波、闪现和冲击波扭曲。
- 黑洞：屏幕空间光线步进、引力透镜、体积吸积盘、多普勒与阴影。
- TAA：独立 `TaaRenderer`，管理历史缓冲、速度缓冲、上一帧深度和相机快照。
- 实例化小行星：当前场景约 15,000 个实例，并处理包围球与阴影裁剪。

## 目录结构

```text
SpaceEngine/
  src/              C++ 源文件与模块封装
  res/shader/       GLSL 着色器
  res/model/        模型资源（未随仓库提交）
  res/texture/      贴图与 HDR 资源（未随仓库提交）
  doc/              技术报告、计划书、手册与专题文档
sence_img/          画面截图（README 展示用）
```

## 构建

- 环境：Windows 10/11，Visual Studio 2022，C++17，x64。
- 工程：打开 `SpaceEngine.sln`。
- 依赖：GLFW、GLAD、GLM、Assimp、stb_image。
- 当前工程的 IncludePath / LibraryPath 指向本机外部依赖目录；在其他机器构建时，需要在 `SpaceEngine/SpaceEngine.vcxproj` 中调整到自己的依赖路径。

## 资源说明

仓库只提交源代码、着色器和文档。`res/model` 与 `res/texture` 体积较大，且包含下载的第三方资源，因授权与仓库大小原因不随仓库分发；`.gitignore` 已排除这两个目录。运行项目时需要自行准备有授权的模型、贴图和 HDR 资源，或使用自己的资源替换。

## 文档

- `doc/BlackHole/README.md`：黑洞专题文档索引
- `doc/整体框架/模块地图.md`：当前主线模块地图、状态归属与帧顺序
- `doc/整体框架/渲染帧流程.md`：一帧内的阶段顺序、TAA 调用点和缓冲区依赖
- `doc/整体框架/模块接口规范.md`：生命周期、资源归属、接口兼容与扩展约定
- `doc/Tech_finding_Report/`：其他子系统的技术报告
- `doc/Proposal/`：计划书
- `doc/Manual/`：参数与调参手册
- `doc/DS_Memory/`：跨会话记忆和状态归档

## 许可

本仓库中的代码和着色器为个人作品，用于作品展示与交流；第三方模型、贴图和 HDR 资源不随仓库分发，其版权归原作者所有。
