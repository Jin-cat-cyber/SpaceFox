# DDGI 外部资料汇编与源码要点

> 本文件是**资料汇编**，不是计划书：只记录四份外部材料的可核事实、数值与出处，以及我**实际读过**的
> 源码位置。**不含选型结论** —— 探针布局、求交方式、存储格式三段怎么组合，留待计划书决定。
> 记于 2026-10-10。
>
> 阅读程度一律标明：**通读** = 逐行读过；**转述** = 材料本身是别人对源码的转述，我未读原始文件；
> **未读** = 我知道它存在但没打开，凡涉及它的判断都要重新核。

---

## §0 材料清单

| # | 材料 | 位置 / 链接 | 阅读程度 |
|---|---|---|---|
| 甲 | DDGI 原理综述（中文，公式与图在复制时丢失） | `DDGI论文.txt`（工程根目录） | 通读（缺公式，位置可定位） |
| 乙 | 某引擎组《GI 方案介绍》（屏幕瓦片探针 + SDF） | `DDGI小文章.txt`（工程根目录） | 通读 |
| 丙 | 《基于 URP 实现 RTXGI-DDGI》（硬件光追工程实践） | `基于URP实现RTXGI-DDGI.txt`（工程根目录） | 通读 |
| 丁 | 上述文章的仓库 `SanYue-TechArt/RTXGI-DDGI-URP` | GitHub，分支 **master** | 通读其中 8 个文件，见 §4 |
| 戊 | 网页版问答记录（三个非光追方案） | `网页版DS问答.txt`（工程根目录） | 通读；其内容我逐条核过，订正见 §10 |
| 己 | RTXGI 官方集成文档 `docs/Integration.md` | GitHub（`refs/heads/main`） | 通读 |
| 庚 | LuxGI 的 README（含 SDF-Tracing 的混合 GI） | GitHub `whztt07/LuxGI` | 只读 README；**源码未读**，其 `Chinese.md` / `English.md` 也未读 |

仓库路径均以 `Assets/Features/Resources/Shaders/` 为前缀，下文只写相对部分。

---

## §1 实现规格：四份材料共同确证的确切数值

| 量 | 值 | 出处 |
|---|---|---|
| 一个 Volume 的探针网格 | 8×8×8（甲）；仓库不限定，由 `_ProbeCount` 给 | 甲 §1 |
| irradiance 图集每探针内区 | **6×6**（`PROBE_IRRADIANCE_TEXELS = 6`） | 丁 `Lib/DDGIInputs.hlsl`（定义，非转述） |
| depth 图集每探针内区 | **14×14**（`PROBE_DISTANCE_TEXELS = 14`） | 同上 |
| 边界 | 四周各一圈，故实际占用 8×8 与 16×16 | 丁 `DDGIUpdateIrradiance.compute` / `DDGIUpdateDistance.compute` 的边界偏移表 |
| depth 图集语义 | x 存 r 的均值，y 存 r 的均值平方（即矩）；**读侧不做反 gamma** | 丁 `DDGIUpdateDistance.compute`、`DDGIFuncs.hlsl` |
| 每探针光线数 | 甲：144（开时间超采样可降到 64）；乙：256，分 4 帧；丁：运行时可变 `_RaysPerProbe` | 甲 §三、乙 §三、丁 `DDGIInputs.hlsl` |
| 固定光线数（重定位/分类专用，方向不随机旋转） | **32**（`RTXGI_DDGI_NUM_FIXED_RAYS`） | 丁 `DDGIInputs.hlsl` |
| 背向命中在 RayBuffer 里的编码 | 距离乘 **`BACKFACE_DEPTH_MULTIPLIER = -0.2`**（取负以区分正反面，同时压动态范围） | 丁 `DDGIInputs.hlsl` + `DDGIRelocateProbe.compute` 里乘 `-5` 还原 |
| 时域混合的历史权重 | 0.97（甲引 NVIDIA 默认） | 甲 §三.4 |
| 时域混合的 gamma | 5.0 | 甲 §三.4；丁 `DDGIUpdateIrradiance.compute` 里 `pow(abs(x), rcp(5.0))` |
| 权重下限 | 甲：`max(0.001, ...)`（三线性）；丁：`MIN_WEIGHT = 0.0001`，另有 `weight = max(1e-6, weight)` | 甲 §二.1、丁 `DDGIInputs.hlsl` / `DDGIFuncs.hlsl` |
| 探针偏移上限 | 不超过探针间距的 **0.45 倍** | 丁 `DDGIRelocateProbe.compute` 的 `0.2025 = 0.45²` 判据；甲 §四.2 说"不超过间距一半" |
| 距离矩的加权核 | `pow(saturate(dot(probeDir, rayDir)), 64)` | 丁 `DDGIUpdateDistance.compute` |
| irradiance 卷积的加权核 | `saturate(dot(probeDir, rayDir))`（一次幂，**不是**通行的"sharpness 50"） | 丁 `DDGIUpdateIrradiance.compute`。⚠️ 甲 §三.3 说的"sharpness 一般取 50"在这份实现里对不上，两者是不同参数化 |
| 距离钳制 | `min(abs(depth), length(_ProbeSize) * 1.5)`（参考 NVIDIA） | 丁 `DDGIUpdateDistance.compute` |

---

## §2 两套互不相同的架构

**架构甲（固定世界体积）**：甲、丙与仓库都是这一套。探针摆在世界空间的一个盒子里，盒子不随相机移动
（丙明说"尚不支持 Volume 旋转，只能是沿坐标轴的 Volume"，仓库里 `_ProbeRotation` 也标着旋转支持在计划中）。
着色点落在 Volume 外时**直接返回 0**，靠近边界时按最外一圈探针的厚度线性淡出。

**架构乙（屏幕瓦片 + 级联 + SDF）**：乙是另一套。把屏幕划成 8×8 像素的瓦片，每片尝试建一个探针，
位置取自深度缓冲；探针网格是**以相机为中心**的多分辨率级联（每级尺寸是上一级两倍）；光线求交走
SDF / 逐帧合成的 GDF；irradiance 用球面谐波存。它必须靠"重用上一帧探针 + 时间积累"来压住相机移动
造成的闪烁。

两者只在三处相同：交点的 Position / Normal / Albedo 当 G-Buffer 走一遍延迟光照；用上一帧的 Volume
提供间接光以实现无限弹射；着色时取周围 8 个探针按三线性 + 方向 + 切比雪夫三系数加权。

⚠️ 乙的探针随相机增删，这一点与"我们的相机在固定一片星带里短距离飞行"的处境相反；而乙相对甲的长处是
**看不见的地方不放探针**。两边取舍留给计划书。

---

## §3 与本工程代码结构对照（均为现行事实，读过）

1. **接收端已经存在，接入点是"换一个 irradiance 来源"**：
   `res/shader/00_SpaceShip/Deferred_Shading2.0/defer_light_ssao_frag2.0.shader` 里
   `vec3 irradiance = texture(irradianceMap, N).rgb;` 与下一行 `vec3 diffuse = irradiance * 2.0 * albedo;`
   —— 这正是 DDGI 渲染式里被提出来的漫反射间接项。
2. **同一份 irradiance 还被另外两路前向着色吃**：飞船（`spaceship_frag5.0.shader`）与火星（`MarsShader`），
   各自的 `setInt("irradianceMap", 0)` 那一套。是否一起换属于范围问题。
3. **甲所说的"把交点的三张图当 G-Buffer 送进延迟管线"，本工程已有这条管线**：
   `gPosition` / `gNormal` / `gAlbedo` / `gPBR` 四个附件 + `glDrawBuffers(4, ...)`，位置是世界空间，格式 RGBA16F。
4. **上下文是 GL 3.3 core**（活跃文件里 `GLFW_CONTEXT_VERSION_MAJOR/MINOR = 3/3`）：有 MRT、有 2D 数组纹理、
   有 3D 纹理；**没有 compute shader、没有 SSBO、没有 image load/store**。
   因此，仓库里所有 `.compute` 文件**一行都不能直接搬**，能搬的只有里面的数学与排布（§4）。
5. **太阳阴影是 per-face 立方体阴影贴图，且投射者按需剔除**（活跃文件里 `AssignCasterFaces(...)` 只挑分面渲染）。
   丙的第一条工程教训（Shadow Map 的剔除会让 GI 漏光，"视野里充满圣光"）**直接命中这条**：
   探针那侧的可见性判定不能复用相机那套阴影。
6. **场景尺度与"何时烘焙"**：太阳是固定点光 `(-50, 50, -600)`；行星在 `(0, -3, 0)`（半径按网格实测）；
   星带是**绕原点的环**（`RingGenerate(ringOuter, ringThickness)`），所以单个体积要罩住整条环就会把大量探针
   浪费在环外的空处与环心空腔里 —— 丙自己也说要用 Collider 精确框定"避免 Probe 浪费"。
   另外星带几何**每次运行随机生成**（`srand(static_cast<unsigned int>(glfwGetTime()))`），
   所以几何相关的烘焙只能放在启动之后，不能离线烤进磁盘。
7. **π 的记账必须在接入时逐项对齐**：我们的延迟着色写的是 `irradiance * 2.0 * albedo`（既有值，来源见
   `形态学抗锯齿` 之外的历史调试，未在本文件追根）；丁那条链是读侧乘 `DDGI_2PI`，而它光线循环里的
   `LambertNoPI()` 意味着 albedo **不带** 1/π。两套约定直接混用会差一个 π，§4.4 末尾给出丁的约定推导。

---

## §4 仓库源码逐文件要点

### 4.1 `Lib/DDGIInputs.hlsl` —— 常量与资源形态

- 常量：见 §1 表与 `DDGI_2PI = 6.2831853071795864f;`（⚠️ 宏体自带分号，当表达式用会出事）。
- 资源：辐照度写 `RWTexture2DArray<float4>`、距离写 `RWTexture2DArray<float2>`，
  **读取另有一套 `_ProbeIrradianceHistory` / `_ProbeDistanceHistory`**。也就是说同一帧里"读到的"和"写进的"
  是两张不同的纹理 —— 这是"用上一帧结果实现无限弹射"的必要条件（否则会读到本帧正在被写的半成品）。
- 探针附加数据 `_ProbeData`：xyz 存偏移量（已除以探针间距）、**w 存状态**。
- 光源：`DirectionalLightBuffer` / `PunctualLightBuffer` 两个 StructuredBuffer，**构造时不做任何剔除**
  （丙解释了原因：URP 的 `GetMainLight` / `GetAdditionalLight` 会做光源剔除，而 GI 需要全局的光源集合）。
- 每探针的随机旋转是一个 `_RandomVector` + `_RandomAngle`，即**整帧一个旋转轴角**，而不是逐探针随机。

### 4.2 `Lib/Common/Packing.hlsl` —— 八面体编解码

`EncodeNormalOctahedron` 与 `DecodeNormalOctahedron` 的完整代码在此（含 `OctWrap`、以及用
`lerp(-1, 1, n.xy >= 0)` 代替三目运算符的写法），另有 16 位打包版 `EncodeNormal16x2` / `DecodeNormal16x2`。
这是把八面体映射从"知道概念"变成"有现成式子"的一份。

### 4.3 `Lib/DDGIProbeIndexing.hlsl` —— 布局、边界、数组切片

- **索引换算**：`DDGIGetProbeIndex` 采用 Y-UP 排布，`probesPerPlane = x * z`、`planeIndex = y`、
  `indexInPlane = x + x_count * z`。
- **切片**：三维探针网格按 **Y 层切成 Texture2DArray 的片**（`coords.z = planeIndex`），
  而不是压成一张 512×64 的二维图。我们的 GL 3.3 有 `GL_TEXTURE_2D_ARRAY`，同样可以这么排，
  省掉图集拼贴的索引换算。
- **边界**：每探针实际占 `内区 + 2` 个纹素。基准 texel 坐标 = `coords * numProbeTexels`，
  **取内容还要再 `+ (1,1,0)`**（基准坐标指向的是 border 的左上角）。采样 UV 为
  `base + numProbeTexels * 0.5 + octant * (内区 * 0.5)` 再除以整图尺寸。
- `DDGIGetProbeUV(probeIndex, direction, ...)` 直接接受方向，内部做八面体编码 —— 接收端调用时不必自己编码。

### 4.4 `Lib/DDGIFuncs.hlsl` —— 接收端全流程 `SampleDDGIIrradiance(P, N, Wo)`

流程依次是：施加 bias、算边界淡出权重、求基准 probe 与 `alpha`、循环 8 个 probe（每轮依次乘三线性、
背面权重、切比雪夫）、压权、归一化、乘 `2π` 与强度、最后乘边界淡出权重。

1. **bias 两版并存**（源码里用 `#if` 切换，注释标明出处）：
   - Adria 版：`(N * 0.2 + V * 0.8) * 0.75 * min(probeSpacing) * b` —— **乘了探针间距**。
   - NVIDIA 版：`N * _NormalBiasMultiplier + V * _ViewBiasMultiplier` —— 不乘间距，靠标量调。
   ⚠️ 源码注释明确写了：bias 必须在**求相对坐标之前**施加，否则三线性插值出现网格瑕疵（Adria 的实现放在后面，会出问题）。
2. **边界淡出** `DDGIGetVolumeBlendWeight`：设 `delta = |p - center| - extents`，若三分量全负则为 1，
   否则逐轴乘 `1 - saturate(delta / probeSpacing)`。即最外一圈探针厚度内线性淡到 0。
3. **三线性**：`alpha = saturate(gridSpaceDistance / probeSpacing)`；
   `trilinear = max(0.001, lerp(1 - alpha, alpha, indexOffset))`，其中 `indexOffset = uint3(j, j>>1, j>>2) & 1`。
4. **背面权重三版**（现在三份材料各给一版，可对照）：
   - Adria：`saturate(dot(probeDir, N))`，硬切。
   - NVIDIA：`wrap = dot(normalize(probePos - unbiasedPos), N) * 0.5 + 0.5; weight *= wrap * wrap + 0.2`，软压且带 0.2 地板。
   - 乙（畅游那篇）：`max(0.0001, wrap) ` 再平方，等价于把地板从 0.2 换成 0.0001。
5. **切比雪夫**：`variance = abs(mean * mean - meanSq)`；仅当 `d > mean` 时
   `cheb = variance / (variance + (mean - d)^2)`，**取三次方**，再 `weight *= max(cheb, 0.05)`；
   最后 `weight = max(1e-6, weight)`。注意三次方写在 `max(..., 0.05)` **之内**。
6. **压权（crush）**：阈值 0.2，`weight < 0.2` 时 `weight *= weight * weight / 0.2^2`，
   而且这一步在**乘三线性之前** —— 压的是"方向 × 可见性"，不动空间插值。
7. **读侧解码**：`irradiance = pow(irradiance, 2.5)`，注释写 "Gamma Correct"。
   ⚠️ 写侧是 `pow(x, 1/5)`（§4.6），两侧指数不一致（2.5 对 5），这一处要回原版核。
8. **归一化之后还有一步 `sumIrradiance *= sumIrradiance`**，再乘 `DDGI_2PI` 与 `_IndirectIntensity`。
   那一步平方**不是**物理量，与它自己的编码/观感配套；我们的线性亮度是 8 到 15 那一档，照抄会直接爆。

**存储约定（据其代码推导，用于对齐 π）**：N 条光线在球面上均匀采样，`w_i = max(cosθ_i, 0)`。
球面上 `max(cosθ, 0)` 的平均值是 `1/4`（因为半球上 `∫cosθ dω = π`，而 `π / 4π = 1/4`），
故 `Σw ≈ N/4`。均匀球面采样的蒙特卡洛估计给出 `E ≈ (4π/N) Σ w_i L_i`。
其存储值为 `s = Σ(w L) / (2 Σw) ≈ (2/N) Σ(wL)`，代入上一式即得 `s ≈ E / (2π)`。
所以**它的存储值 = E / (2π)**，接收端乘 `2π` 还原 E。⚠️ 这条推导只在"光线循环里的 BRDF 不含 1/π
（`LambertNoPI`）"的前提下闭合；换一套 BRDF 约定，则 `2` 与 `2π` 都要重新配。

### 4.5 `DDGIRelocateProbe.compute` —— 重定位

**只用固定光线**：`numRays = min(_RaysPerProbe, RTXGI_DDGI_NUM_FIXED_RAYS)`（32 条），
因为固定光线方向不随机旋转，结果才时域稳定。四分支决策：

1. **探针在几何体内部**：`closestBackfaceIndex != -1` 且 `背面光线数 / 光线数 > _ProbeFixedRayBackfaceThreshold`
   时，沿"最近的那个背向命中方向"往外推，位移 = `closestBackfaceDistance + _ProbeMinFrontfaceDistance * 0.5`。
2. **探针离表面太近**：`closestFrontfaceDistance < _ProbeMinFrontfaceDistance` 时，若
   `dot(最近正向方向, 最远正向方向) <= 0`（两者大致反向，说明外面是开阔的），则朝最远正向方向挪。
   ⚠️ 源码此处写法是 `fullOffset = offset + farthestFrontfaceDirection;` —— **看起来漏乘了距离因子**
   （上面刚算出的 `farthestFrontfaceDistance` 没被用上）。要用这一支必须回 RTXGI 原版对照。
3. **探针附近什么都没有**：`closestFrontfaceDistance > _ProbeMinFrontfaceDistance` 时，把偏移朝零拉回，
   步长 `min(closestFrontfaceDistance - 阈值, length(offset))`。
4. **上限**：`normalizedOffset = fullOffset / probeSpacing`，仅当 `dot(normalizedOffset, normalizedOffset) < 0.2025`
   （即 `0.45²`）才接受，也就是**偏移量不超过探针间距的 0.45 倍**。
   这与甲说的"不能超过间距一半"是同一个约束的两种写法。

另外：这一帧算出的 offset 会在**下一帧**被光线追踪阶段用上（甲 §四.2 与丙都这么说），即 offset 自身也是时域渐进的。

### 4.6 `DDGIUpdateIrradiance.compute` —— 卷积、时域混合、variability、边界表

- **卷积**（每探针 6×6 = 36 个线程，每线程负责一个八面体纹素）：对全部光线做
  `weight = saturate(dot(probeDirection, rayDirection))`，累加 `weight * radiance` 与 `weight`；
  收尾 `result.rgb *= 1 / max(2 * result.a, epsilon)` —— 那个 `2` 与 §4.4 的 `2π` 是一对。
- **时域混合**：`hysteresis = _HistoryBlendWeight`；历史为空（`dot(prev, prev) == 0`）时置 0（即完全取当前帧）。
  然后 `result.rgb = pow(abs(result.rgb), rcp(5.0))`，再做
  `lerpDelta = (1 - hysteresis) * delta`、`result = prev + lerpDelta`。
- **两个保护**：① 若 `max(prev - result) > 0.2`（光变化剧烈）则 `hysteresis = max(0, hysteresis - 0.75)`；
  ② 若 `luminance(delta) > 1.0` 则 `delta *= 0.25`。
  ③ 还有一条防"卡住"的：当结果低于历史时，把变化量下限钳到 `1/1024`。
- **Probe Variability 的定义**：`coefficientOfVariation = sqrt(luminance(sigma²)) / luminance(mean)`，
  其中 `sigma² = (sample - prev) * (sample - mean)`。写进一张 `RWTexture2DArray<float>`。
- **边界表**：`BORDER_TEXELS = 6*4 + 4 = 28`（8×8 减 6×6 正好 28），一张硬编码的
  `uint4(srcX, srcY, dstX, dstY)` 表：四条边的源坐标取 1..6、目标取 0 或 7；**四个角是源取对角内区**
  （例如 `uint4(1, 1, 7, 7)`）。这就是甲 §1.2 所说的"倒边复制 + 四角取对角"的具体实现。

### 4.7 `DDGIUpdateDistance.compute` —— 距离矩

结构同 4.6，差别在三处：

1. **加权核是 `pow(saturate(dot(...)), 64)`**，比辐照度那次（一次幂）尖锐得多 —— 因为距离矩要的是
   "这个纹素方向上的可见表面"，需要窄核才不会被邻近方向的表面污染。
2. 每条光线的深度先钳制：`depth = min(abs(depth), length(probeSpacing) * 1.5)`（注明参考 NVIDIA）。
3. 存的是 `float2(mean(d), mean(d²))`，即切比雪夫测试用的两个矩。时域混合用**补权重**
   `lerp(prev, result, saturate(1 - _HistoryBlendWeight))`，且历史为空时取 1。

边界表是同一套结构，`BORDER_TEXELS = 14*4 + 4 = 60`（16×16 减 14×14 = 60）。

### 4.8 `DDGIReduction.compute` —— variability 的两级平均

两个 kernel（`DDGIReductionCS` / `DDGIExtraReductionCS`）把逐纹素的 variability 逐级平均成一张低分辨率的
`_ProbeVariabilityAverage`，用 wave 级内建（`WaveActiveSum` 等）加共享内存规约。**用途是把"这片区域的光
变化有多大"变成一个可比较的标量**，据丙与 README 的说法，它服务于 Probe 分类（决定哪些探针还需要重打光线）。

⚠️ 这份文件里有一个平台坑值得记一笔：Unity 不提供查询 wave lane count 的接口，HDRP 的兜底值 64 在
NVIDIA 的 32 上会让共享数组越界并产出 NaN，作者自己把兜底改成 32 并写了长注释。这类"波前内建函数 + 平台差异"
是 compute 路线的隐性成本，与我们无 compute 的处境无关，但值得记在"若将来升级到 compute"的风险清单里。

### 4.9 未读文件（凡涉及它们的话都要重新核）

`DDGIRayTracing.raytrace`、`LitRayTracing.raytrace`、`LitRayTracing.shader`、`Lib/LitRayTracingForwardPass.hlsl`、
`Lib/LitRayTracingInput.hlsl`、`DDGIProbeClassification.compute`、`DDGIVisualize.shader`、
`Lib/Common/RayTracingCommon.hlsl`（只读了其中"相机光线生成 + 阴影光线"两段）、以及全部 C# 侧（`DDGIFeature.cs` 65 KB）。

---

## §5 照抄会咬人的清单（都不在数学里，而在这些细节上）

| 项 | 症状 / 风险 |
|---|---|
| 接收端 bias 施加的位置 | 放在求相对坐标之后会让三线性插值出现网格瑕疵（源码注释明确警告） |
| `DDGI_2PI` 宏体自带分号 | 只在当语句用的时候侥幸能编，当表达式用会炸 |
| 写侧 `pow(x, 1/5)` 对读侧 `pow(x, 2.5)` | 两侧指数不一致，亮度会错但不是错得离谱，属于"看着还行其实不对" |
| 归一化后再 `sumIrradiance *= sumIrradiance` | 非物理项，与它的编码配套；我们的亮度档位照抄会爆 |
| `epsilon` 的双重缩放（先 `*1e-9`，参与减法后又 `*1e-9`） | 防除零的守卫，数值本身没有物理意义，不该照抄具体值 |
| 重定位第 2 支疑似漏乘距离因子 | 见 §4.5；要回 RTXGI 原版对照 |
| 边界表是硬编码的 28 / 60 项 | 内区尺寸一改，表必须重算（不是运行时算出来的） |
| 背向深度乘数 `-0.2` 与还原用的 `* -5` | 成对出现，改一处必须改另一处 |
| `0.2025` 与 `0.45` | 同一个约束的平方与开方，改动时要同时改 |

---

## §6 第三篇的工程教训（可直接当验收原则）

1. **"全局光照可以不够亮，但该暗的地方一定要暗，阴影的重要性远大于受光的重要性。"**
   —— 比"看着更亮了"可靠得多，建议作为 DDGI 的验收基准句。
2. **Shadow Map 的剔除会毁掉 GI**：视锥剔除掉的几何在 GI 里本该参与遮挡，症状是"该暗的地方亮起来"，
   而且程度随阴影相机的远裁剪面变化、不可控。丙的结论是改用全局结构（它用光追）重算可见性。
   对我们而言：**不能拿相机那套 per-face 立方体阴影贴图去给探针算可见性**（§3.5）。
3. **递归/深度上限给少了会直接崩**（丙的 `#pragma max_recursion_depth 2`）：GPU 代码不会抛异常。
4. **光源收集不能走带剔除的接口**：丙直接 `FindObjectsOfType<Light>` 自建缓冲区。我们的光源只有一盏固定的
   太阳点光，这条暂时不构成问题，但如果将来出现"探针看到的灯"与"相机看到的灯"不一致，就是同一个坑。

---

## §7 仍未解决的问题（待补材料，或待我们自己定）

1. **探针在没有硬件光追时怎么拿到交点** —— 甲乙丙丁给的都不适用于 GL 3.3 的即时处境（硬件光追 / SDF / 逐帧
   离线预计算）。现有的外部范例有两个：**庚 LuxGI**（同一套代码同时支持 Ray-Tracing 与 SDF-Tracing，其 SDF
   路径就是非光追形态，且有中文文档；但我只读了 README）与戊列出的"立方体深度贴图 + 光线步进"。
   ⚠️ 但要分清两件事：**从探针位置渲染六面 G-Buffer** 与 **只有深度图时做光线步进** 不是一回事 ——
   前者每个 texel 直接就是一条"一次命中"的光线，不需要步进；步进是"手上只有深度"时的替代手段。
   这条区分是本文件作者的判断，留给计划书定夺。
2. **烘焙成本的量级**：探针间距取多少、每探针多少条光线才够，我们星带是半径 200 的环、石头半径 0.33，
   与 Sponza 那种室内尺度差得远，外部经验值参考价值有限。
3. **可量的验收判据**：目前只有 §6.1 那句原则与"与离线参考对比"这种定性的说法，还没有具体度量。
   （对照：上一轮 TAA 最大的教训就是判据一次都没跑。）
4. **PROBE_IRRADIANCE_TEXELS 取 6 是否够**：6×6 的八面体方向分辨率在我们"环状稀疏几何"下会怎样，未知。

---

## §8 出处

- 甲 `DDGI论文.txt`（工程根目录，中文综述，公式与图在复制时丢失）
- 乙 `DDGI小文章.txt`（工程根目录，某引擎组《GI 方案介绍》）
- 丙 `基于URP实现RTXGI-DDGI.txt`（工程根目录）与
  [知乎原文](https://zhuanlan.zhihu.com/p/698127347)
- 丁 [SanYue-TechArt/RTXGI-DDGI-URP](https://github.com/SanYue-TechArt/RTXGI-DDGI-URP)（master 分支）
- 上游参考：[NVIDIA RTXGI-DDGI](https://github.com/NVIDIAGameWorks/RTXGI-DDGI)、
  [Adria-DX12](https://github.com/mateeeeeee/Adria-DX12)、
  [Majercik 2019 DDGI（JCGT 8(2)）](https://jcgt.org/published/0008/02/01/)、
  [NVIDIA RTXGI 2020 演讲](https://developer.download.nvidia.cn/rtx/rtxgi/NVIDIA-RTXGI-03-23-2020-v2.pdf)
- [RTXGI 官方集成文档](https://raw.githubusercontent.com/NVIDIAGameWorks/RTXGI-DDGI/refs/heads/main/docs/Integration.md)（己；7 步顺序与"用几何法线而非着色法线"）
- [NVIDIA 官方博客：Integrating DDGI](https://developer.nvidia.com/blog/an-engineers-guide-to-integrating-ddgi)（**未读**）
- [LuxGI](https://github.com/whztt07/LuxGI)（庚；含 SDF-Tracing 的非光追路径，Vulkan 1.3 完整引擎，**源码未读**）
- [DDGI 作者主页上的说明](https://morgan3d.github.io/articles/2019-04-01-ddgi/)（**未读**）
- [Dynamic Diffuse Global Illumination Resampling（arXiv 2108.05263）](http://arxiv.org/pdf/2108.05263)（**未读**）
- 待补：Majercik 2021 ScalingGI、McGuire 2017 LightField、浙大 SDF DDGI（TGDC2020）、
  RTXGI 的 DDGIVolume 文档（`docs/DDGIVolume.md`，我抓取时超时，未读）

---

## §9 升级到 GL 4.3 的就绪度核查（现状事实，2026-10-10 实测）

| 项 | 事实 | 依据 |
|---|---|---|
| glad 生成到哪个版本 | **只到 3.3**：`src/glad.c` 里只有 `GLAD_GL_VERSION_3_3` 与 `load_GL_VERSION_3_3`；`glDispatchCompute`、`glTexStorage3D`、`glShaderStorageBlockBinding`、`GL_VERSION_4_*` 在全工程**零命中** | 逐项 grep |
| glad 头文件在哪 | **不在工作区内**：`C:\Users\35718\Desktop\My_Libs\Include\glad\glad.h`（另有 `C:\Users\35718\Desktop\OpenGL\glad\include\glad\glad.h`，同为 108745 字节，很可能是同一份副本） | 枚举 Desktop 树 |
| 包含路径来源 | **未确认**：工程文件里没有 `AdditionalIncludeDirectories`，机器级属性表 `%LOCALAPPDATA%\Microsoft\MSBuild\v4.0\Microsoft.Cpp.x64.user.props` 也不存在 | grep + Test-Path |
| `Shader` 类支持的阶段 | `GL_VERTEX_SHADER`、`GL_FRAGMENT_SHADER`，以及可选的 `GL_GEOMETRY_SHADER`；**没有 compute 接线** | `src/Shader.cpp` 的三处 `glCreateShader` |

由此得出两条操作约束：

1. **重生成 glad 这一步我做不到** —— 头文件在工作区之外，而本工程的文件沙箱只覆盖
   `C:\Users\35718\Desktop\OpenGL_Learning`。这一步只能由用户执行，且要先确认上述两份里**哪一份真正生效**。
2. **走 compute 还要给 `Shader` 类补一条阶段分支** —— 不大，但属于"共享 `.cpp` 的接口改动"，
   按本工程 §1 的分叉规矩，受影响的是所有版本（`Shader.{h,cpp}` 是常编译的单 TU 文件）。

**判断（未验证）**：GLSL 的 `#version` 与上下文版本是解耦的，现有 `#version 330 core` 的着色器在 4.3 上下文下
应当照旧可编，所以升级的风险集中在上面这两处，而不是散在全工程的着色器上。**这条没有实机验证过。**

**几条不必等升级的路线**（前两条是判断，第三条是机制事实）：

1. 探针**六面 G-Buffer 捕获 + 图集卷积 + 全屏采样**：官方集成文档（己）明说 irradiance 查询
   "in a fullscreen compute **or pixel shader**"，像素着色器是被官方认可的形态，不是将就。
2. **体素化**：GL 3.3 已有几何着色器与分层渲染（`gl_Layer` + `glFramebufferTextureLayer`），
   在 3D 纹理里步进光线也不需要 compute。
3. **图集更新是 gather 不是 scatter**：每个图集纹素收集一批光线，逐纹素独立，不需要原子操作。
   真正需要 compute / image load-store 的是"散射写"那一类（例如 surfel 累积）。

---

## §10 对戊（网页版问答）的订正

方向是对的（它给的骨架与甲、丙、丁一致：探针位置渲染六面、每个方向找交点、交点处算间接光、存进探针、
主渲染时采样），但有四处会被带偏：

1. **"只能捕捉到探针周围可见的物体（屏幕空间的思想）"** —— 措辞不准。立方体捕获得到的是
   **从探针位置看出去的最近表面**，与主相机无关；而这个可见集恰恰就是探针所需要的。真正的边界是
   深度图的分辨率与"探针是否卡在几何体内部"，不是屏幕空间。
2. **"SSGI 作为探针的补充，从探针的屏幕空间位置出发"** —— SSGI 是**逐像素**的，谈不上"从探针出发"，
   它也不提供任何探针求交的手段；它是一套并列的 GI 方案，只能当"细节补充"混进来。
   ⚠️ 它自己也承认"探针转动视角时可能会闪烁"，而本工程刚从"点状闪烁"那一轮里走出来。
3. **"写一个计算着色器 + 光线步进"这两层多数可以省** —— 全屏片元 pass 就够（见 §9.1），
   而步进只在"手上只有深度图"时才需要（见 §7.1）。
4. **"存到探针的球谐系数里"** —— SH 是一种存储选择，不是必经之路；丁的八面体图集是并列的另一条（见 §4.2 / §4.3）。

---

## §11 星带的密度量级（由源码参数推导，2026-10-10）

这一节不是外部资料，是**读本工程源码后算出来的**，直接决定探针网格怎么摆。全部参数出处为
`src/SpaceShip28.0.cpp` 的 `RocksModelMatricesInit`。

### 11.1 输入（照抄源码）

- 数量 `amount = 25000`。
- 位置：`angle = i / amount * 360`，`x = sin(angle) * 200 + dx`、`z = cos(angle) * 200 + dz`、
  `y = dy * 0.1`，其中 `dx, dy, dz` 都是 `rand() % 4000 / 100 - 20`，即均匀落在 `[-20, 20]`。
  于是 `y` 落在 `[-2, 2]`。
- 缩放：先取 `base = (rand() % 30) / 100 + 0.01`（即 `{0.01, 0.02, ..., 0.30}` 上的均匀分布），再按
  `i % 200 == 0` 乘 6、否则 `i % 20 == 0` 乘 3、否则 `i % 5 == 0` 乘 1.5、否则乘 1。
  四档的占比分别是 `125/25000 = 0.5%`、`1125/25000 = 4.5%`、`3750/25000 = 15%`、`20000/25000 = 80%`。
- 网格包围球半径 `rockMeshBoundR = 2.1426`（早前数 `res/model/rock/rock.obj` 的 98 个顶点得到）。

### 11.2 平均尺寸

由 `base` 的均匀分布（步长 0.01，`k = 1..30`）：

- 一阶矩 `⟨base²⟩ = 10⁻⁴ × (Σ_{k=1..30} k²) / 30 = 10⁻⁴ × 9455 / 30 = 0.031517`（Σk² = 9455）。
- 缩放倍率的矩（按上面四档占比加权）：`⟨m⟩ = 0.005×6 + 0.045×3 + 0.15×1.5 + 0.8×1 = 1.19`；
  `⟨m²⟩ = 0.005×36 + 0.045×9 + 0.15×2.25 + 0.8×1 = 1.7225`；
  `⟨m³⟩ = 0.005×216 + 0.045×27 + 0.15×3.375 + 0.8×1 = 3.60125`。
- 因此 `⟨s²⟩ = ⟨base²⟩ × ⟨m²⟩ = 0.05429`（`base` 与 `m` 独立），
  `⟨r²⟩ = 2.1426² × 0.05429 = 0.2493`，**均方根半径 `r_rms = 0.4993`**；
  平均半径 `⟨r⟩ = 2.1426 × (0.155 × 1.19) = 0.3953`。
- 平均迎光截面积 `⟨σ⟩ = π ⟨r²⟩ = 0.7829`（单位²）。
  ⚠️ 注意最大一档：`scale = 0.30 × 6 = 1.8` 给出 `r = 3.86`，**比星带自身的半厚度 2 还大** ——
  星带是一张"厚度与最大的石头同量级"的薄片。

### 11.3 体积与数密度

`(x, z)` 的取值集合是"半径 200 的圆"与"边长 40 的正方形"的 Minkowski 和，其面积为
`周长 × 40 + 40² = 2π×200×40 + 1600 = 51865`（单位²）。乘上竖直高度 `2 - (-2) = 4`：

`V = 51865 × 4 = 207462`（单位³），故数密度

`n = 25000 / 207462 = 0.12050`（每单位³）。

### 11.4 三个关键光学量

- **脸部（沿 y 方向穿透）**：光学厚度 `τ = n ⟨σ⟩ × 4 = 0.09434 × 4 = 0.377`，命中概率 `1 - e^{-0.377} = 31.4%`。
  一致性校验：`Σσ / A = (25000 × 0.7829) / 51865 = 0.3774`，与 τ 相等（薄片的面积覆盖率就是法向光学厚度）。
- **径向（横穿那 40 单位宽度）**：`τ = 0.09434 × 40 = 3.77`，命中概率 `97.7%`。
- **切向（沿环走）**：`τ = 0.09434 × 400 = 37.7`，完全不透明。
- **平均自由程**：`1 / (n ⟨σ⟩) = 10.6` 单位 —— **在星带内部，一条光线平均走 10.6 单位就撞到石头。**

### 11.5 石头占的体积比

`⟨r³⟩ = 2.1426³ × ⟨s³⟩`，其中 `⟨s³⟩ = ⟨base³⟩ × ⟨m³⟩`，
`⟨base³⟩ = 10⁻⁶ × (Σ k³)/30 = 10⁻⁶ × 216225/30 = 0.0072075`（Σ_{k=1..30} k³ = (30×31/2)² = 216225），
故 `⟨s³⟩ = 0.0072075 × 3.60125 = 0.025956`，`⟨r³⟩ = 0.25534`。

总体积 `25000 × (4/3)π × 0.25534 = 26741`（单位³），体积占比

`26741 / 207462 = 12.9%`。

（这是按**包围球**算的；真实网格只填满包围球的一部分，所以实际"点在石头里"的比例要低一些，量级仍是百分之几到十几。）

### 11.6 对探针布置的后果（本节的重点）

1. **均匀世界体积网格几乎买不到星带内部的间接光。** 若用包住整条环的立方体（边长至少 440）摆
   8×8×8 = 512 个探针，间距 `440 / 7 = 63` 单位；而星带体积只占该立方体的
   `207462 / 440³ = 0.24%`，**期望落在星带内的探针只有约 1.2 个**。也就是说：512 个探针里
   约 1 个能"看见"星带内部，其余都在空处。
2. **能买到的是"星带作为一个整体向外反射光"**：位于星带上下的探针会看到那条明亮的环带，
   于是飞船、行星、以及星带外缘的石头会吃到这份反射光。这一层是低成本的。
3. **要照亮石头自己的暗面（逐石头级别的间接光），探针必须进到星带内部**，间距不能大于那 40 单位的
   径向宽度、理想情况下要与 10.6 单位的平均自由程同量级。按间距 10 单位算，
   需要 `(440/10)³ = 85184` 个探针，与 512 差两个半数量级；按 4 单位算则超过一百万。
   因此这一层**不能靠"把网格加密"解决**，只能靠**让探针贴合星带布置**（例如沿环的中面分布），
   或者放弃逐石头级别的间接光。
4. **探针会被石头包住**：体积占比约 13%（按包围球）意味着，按体积均匀撒的探针里约每八个有一个落在
   石头内部。**探针重定位（§4.5）在这个场景不是可选项。**

---

## §12 间接光幅度的离线估算（2026-10-10，脚本 `_analysis/belt_gi_estimate.ps1`）

目的：回答"星带的间接光到底有多大"，因为 §11 只给了密度，没给光。

### 12.1 模型（全部假设，无隐藏修正）

- 几何：按 `RocksModelMatricesInit` 的同分布重建 25000 块石头；石头当**兰伯特球**，反照率 `ρ`
  （真实值来自 `material_diffuse` 贴图，**未测**，所以线性扫描）。
- 太阳：点光 `(-50, 50, -600)`，辐照度 `E_0(d) = 200 / (1 + 2e-4 d + 5e-6 d²)`。
  ⚠️ 求交时按**平行光**处理（源在 600 外、星带横跨 400，最坏角度误差约 18°）——有意简化，已记录。
- **打阴影线**（星带自遮挡严重，这是本估算的核心）；阴影线上限 120 单位（超过后光已被 `e^{-0.094×120}` 衰减掉）。
- 主光线与阴影线都只对**查询点 80 单位内的石头子集**求交（更远的石头张角小于 `(0.5/80)² ≈ 4e-5` 球面度）。
- 只算**一次弹射**（撞到石头即停），不含行星、不含多次弹射。**行星那项在 12.4 单独补。**

### 12.2 自检（都过）

| 检查 | 实测 | 解析预期 |
|---|---|---|
| 平均半径 | 0.3950 | 0.395（§11.2） |
| 最大半径 | 3.7281 | 3.86（差在随机种子） |
| 石头体积占比 | 0.1230 | 0.129（§11.5） |
| 法向投影覆盖率 | 0.373 | 0.377（§11.4） |
| 命中率（石头表面射出的随机方向） | 0.338 | `1 - e^{-0.377} = 0.314` |

最后一行那个"命中距离均值 17.78 对解析 10.6"**不是错误**：竖直方向的射线几单位内就穿出薄片、
记作未命中而**被排除在均值之外**，剩下的是沿环走的长程命中。解析的 10.6 是无限介质的无条件均值。

### 12.3 结果

填充（暗面接收到的间接辐照度）与 `E_0` 的比：

- **实测范围 `0.5%` 到 `4.2%`，中位数约 `1.7%`**；等值于**平均直射（`0.25 E_0`）的 `6%` 到 `12%`**。
- 反照率扫描严格线性（`ρ = 0.2 / 0.3 / 0.5` 给出 `0.222 / 0.334 / 0.556`），说明代码别处没有非线性。
- ⚠️ **方位之间的差异不可信**：每个配置只有 48 条方向，而"命中且受光"的方向只占 2% 到 19%，
  于是那几个受光方向主导整个积分，逐格噪声大于方位之间的真实差别。**只有量级可信。**

换算到画面（受光面辐亮度 `(ρ/π)E_0 ≈ 10` 线性）：

| | 辐亮度（线性） | Uncharted2 + gamma 后的显示值 |
|---|---|---|
| 受光面 | ≈ 10 | ≈ 0.96 |
| 间接光填充（本次实测） | 0.05 到 0.20 | ≈ 0.16 升到 ≈ 0.30 |
| 现在暗面（环境立方图 + `spaceAmbient`） | 0.01 到 0.05 | ≈ 0.12 到 0.19 |

因此，**第一档买到的是"星带暗面抬起来一档"（显示值大约翻一倍上下），不是改头换面。**
⚠️ **订正**：本节写作前给出的解析估算（`E_ind ∈ [0.03, 0.10] E_0`）**偏乐观约 3 倍** ——
原因是把"可见且受光的半球比例"估成 `0.15~0.5`，实测只有 `0.025~0.21`：星带是**薄片**，
一块石头的背阳半球大部分看到的是**天空**，不是受光的邻石。

### 12.4 行星那一项（仿真没算，改解析）

行星模型 `res/model/glb_model/planet/mars_2k.glb` 的 POSITION 包围盒是 `±50` 的立方体，
而代码里 `planetRadius = (max|v|) × 0.8`（`planetScale = 0.8`），故**行星半径 `R_p = 40`**，位置 `(0, -3, 0)`。

行星对着色点相当于一块角半径 `θ` 的均匀亮盘。由 `E = ∫ L cosθ dω` 对均匀盘积分得
`E = π L_p sin²θ`。星带到行星距离 `d = 200`，故 `sinθ = 40/200 = 0.2`，`sin²θ = 0.04`。

行星受光面辐亮度 `L_p = (ρ_p/π) · E_sun(行星)`；行星距太阳约 600，
`E_sun = 200 / (1 + 0.12 + 1.8) = 68.5`，取 `ρ_p = 0.2` 得 `L_p = 4.36`。

于是 `E_planet = π × 4.36 × 0.04 = 0.548` —— 与 §12.3 的石头弹射填充（`0.5~2.5`）**同量级，不可忽略**。
⚠️ `ρ_p` 未测（`mars_2k` 的材质），这项按 `ρ_p` 线性缩放。

顺手算了遮挡：从背阳弧 `(0,0,200)` 朝太阳的射线到原点最近距离约 `17.7 < 40`，
**行星会在背阳弧上投下阴影**；向阳弧 `(0,0,-200)` 朝太阳的射线离原点最近就是它自己（200），不被遮。

### 12.5 由本节直接得到的一条更便宜的路（留给计划书）

既然"行星反光"这一项本身就能解析地写成一块亮盘的贡献，它可以**不靠探针**直接加进光照：
把行星当成一个**次级光源**（球面已知、受太阳照射、兰伯特反射），着色时多算一项即可。
代价是几个 uniform 加一段着色器，没有探针、没有图集、没有重定位、也没有时间维的不稳定。
它买不到的是星带自己的终止线结构（那需要 §11 的贴合式探针）。
