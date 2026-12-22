#version 330 core
in vec2 vUV;
out vec4 FragColor;

// =====================================================================
// 6.0：照抄 Shadertoy《GR BH with volume accretion disk》(4XcfR2) 的盘
//
// 与原文的差异，只有这五条，其余逐段照抄：
//   1. 相机用场景的自由相机：射线从 invViewProj 重建，不用 iMouse 轨道相机；
//   2. 盘系步进：把相机与射线一次性旋到"盘系"（+y 为盘法向），盘因此在 y=0 平面，
//      省掉原文每个采样点两次 4x4 乘；
//   3. 穿越采样的随机抖动取 0（原文那一下是喂 TAA 的，我们没有 TAA）；
//   4. 去掉像素抖动、TAA、以及套 bloom 前的逆 tonemap；
//   5. 温度用 uDiskTpeak 归一化，等价于原文的 diskA + QuadraticedPeakTemperature。
//
// 保留的原文机制（观感来源，一条都不许省）：
//   - 解析穿越采样：光线跨过盘面就在盘内强行采一次（治薄盘漏采）；
//   - 盘厚 = Thin * Shape(EffectiveRadius, 4, 0.9)，并受噪声调制；
//   - 螺旋相位 SpiralTheta + RotPosR 径向漂移；
//   - 温度到 KelvinToRgb，亮度 4.5*(T/Tpeak)^4，红移只改温度与一个线性因子；
//   - 三条颜色修正：外缘淡出、pow(...,9) 不对称、对勾函数压暗。
//
// 透镜：方向更新用的是原文那一步（1.5*Rs*cos^3/d^2），它就是 M2 的精确曲率律，
// 与 理论_精确曲率律（M2）_推导与现状对照.md §1 等价，不需要另外的 RK4。
// =====================================================================

uniform sampler2D   envMap;        // 2D 等距柱状 HDR，与 5.0 同一张 space_fox.hdr
// ---- TAA：静止相机的指数累积，照 BufferA 535-543 行 ----
uniform sampler2D   uPrevFrame;    // 本 pass 上一帧的输出
uniform float       uBlendWeight;  // 本帧权重，1.0 = 不累积
uniform float       uFrame;        // 帧计数，喂抖动

uniform vec2  uScreenSize;
uniform mat4  invViewProj;
uniform vec3  camPos;
uniform vec3  uHolePos;
uniform float uWorldRs;        // 世界单位下的 Rs

uniform float uDiskInnerRs;    // 盘内缘（Rs），原文 0.7*RmsRatio = 2.1
uniform float uDiskOuterRs;    // 盘外缘（Rs），原文 12.0
uniform float uDiskThinRs;     // 盘半厚参数（Rs），原文 0.5
uniform float uDiskTpeak;      // 峰值色温（K）
uniform float uShiftMax;       // 红移亮度上限，原文 1.25
uniform float uDiskTime;       // 盘时间，等于 iTime * TimeRate
uniform float uDiskIntensity;  // 总增益（原文无此旋钮，给 1.0）
uniform vec3  uDiskNormal;     // 盘法向（世界系），原文 normalize((0.2,1,0))

uniform int   uMaxSteps;
uniform float uEscape;         // 距离上限（Rs），兜底用

#define PI 3.14159265359

// 方向到等距柱状 uv，与 5.0 的 dirToEquirect 一致
vec2 dirToEquirect(vec3 d)
{
    return vec2(atan(d.z, d.x) / (2.0 * PI) + 0.5,
                asin(clamp(d.y, -1.0, 1.0)) / PI + 0.5);
}
#define MAX_STEPS 4096

// 原文 BufferA 32-35 行的抖动函数
float RandomStep(vec2 Input, float Seed)
{
    return fract(sin(dot(Input + fract(11.4514 * sin(Seed)), vec2(12.9898, 78.233))) * 43758.5453);
}

// ---------------------------------------------------------------- 工具函数

float CubicInterpolate(float x)
{
    return 3.0 * x * x - 2.0 * x * x * x;
}

float PerlinNoise(vec3 Position)
{
    vec3 PosInt   = floor(Position);
    vec3 PosFloat = fract(Position);

    float v000 = 2.0 * fract(sin(dot(vec3(PosInt.x,       PosInt.y,       PosInt.z),       vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v100 = 2.0 * fract(sin(dot(vec3(PosInt.x + 1.0, PosInt.y,       PosInt.z),       vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v010 = 2.0 * fract(sin(dot(vec3(PosInt.x,       PosInt.y + 1.0, PosInt.z),       vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v110 = 2.0 * fract(sin(dot(vec3(PosInt.x + 1.0, PosInt.y + 1.0, PosInt.z),       vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v001 = 2.0 * fract(sin(dot(vec3(PosInt.x,       PosInt.y,       PosInt.z + 1.0), vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v101 = 2.0 * fract(sin(dot(vec3(PosInt.x + 1.0, PosInt.y,       PosInt.z + 1.0), vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v011 = 2.0 * fract(sin(dot(vec3(PosInt.x,       PosInt.y + 1.0, PosInt.z + 1.0), vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;
    float v111 = 2.0 * fract(sin(dot(vec3(PosInt.x + 1.0, PosInt.y + 1.0, PosInt.z + 1.0), vec3(12.9898, 78.233, 213.765))) * 43758.5453) - 1.0;

    float v00 = v001 * CubicInterpolate(PosFloat.z) + v000 * CubicInterpolate(1.0 - PosFloat.z);
    float v10 = v101 * CubicInterpolate(PosFloat.z) + v100 * CubicInterpolate(1.0 - PosFloat.z);
    float v01 = v011 * CubicInterpolate(PosFloat.z) + v010 * CubicInterpolate(1.0 - PosFloat.z);
    float v11 = v111 * CubicInterpolate(PosFloat.z) + v110 * CubicInterpolate(1.0 - PosFloat.z);
    float v0  = v01  * CubicInterpolate(PosFloat.y) + v00  * CubicInterpolate(1.0 - PosFloat.y);
    float v1  = v11  * CubicInterpolate(PosFloat.y) + v10  * CubicInterpolate(1.0 - PosFloat.y);

    return v1 * CubicInterpolate(PosFloat.x) + v0 * CubicInterpolate(1.0 - PosFloat.x);
}

float SoftSaturate(float x)
{
    return 1.0 - 1.0 / (max(x, 0.0) + 1.0);
}

// 倍频 pow(3, Level)，累乘 (1 + 0.1*Perlin)，最后 log(1 + (0.1*acc)^contrast)
float GenerateAccretionDiskNoise(vec3 Position, int NoiseStartLevel, int NoiseEndLevel, float ContrastLevel)
{
    float NoiseAccumulator = 10.0;
    float NoiseFrequency   = 1.0;

    for (int Level = NoiseStartLevel; Level < NoiseEndLevel; ++Level)
    {
        NoiseFrequency = pow(3.0, float(Level));
        vec3 ScaledPosition = vec3(NoiseFrequency * Position.x, NoiseFrequency * Position.y, NoiseFrequency * Position.z);
        NoiseAccumulator *= (1.0 + 0.1 * PerlinNoise(ScaledPosition));
    }

    return log(1.0 + pow(0.1 * NoiseAccumulator, ContrastLevel));
}

// 两个平面向量的夹角，0 到 2pi，带三支分支（原文如此）
float Vec2ToTheta(vec2 v1, vec2 v2)
{
    float det = v1.x * v2.y - v1.y * v2.x;
    float d   = dot(v1, v2);
    float s   = asin(0.999999 * det / length(v1) / length(v2));

    if (d > 0.0)
    {
        return s;
    }
    else if (d < 0.0 && -det < 0.0)
    {
        return PI - s;
    }
    else if (d < 0.0 && -det > 0.0)
    {
        return -PI - s;
    }

    return 0.0;   // 原文没有这一支，补上以免"未覆盖所有路径"
}

vec3 KelvinToRgb(float Kelvin)
{
    if (Kelvin < 400.01)
    {
        return vec3(0.0);
    }

    float Teff     = (Kelvin - 6500.0) / (6500.0 * Kelvin * 2.2);
    vec3  RgbColor = vec3(0.0);

    RgbColor.r = exp(2.05539304e4 * Teff);
    RgbColor.g = exp(2.63463675e4 * Teff);
    RgbColor.b = exp(3.30145739e4 * Teff);

    float BrightnessScale = 1.0 / max(max(RgbColor.r, RgbColor.g), RgbColor.b);

    if (Kelvin < 1000.0)
    {
        BrightnessScale *= (Kelvin - 400.0) / 600.0;
    }

    return RgbColor * BrightnessScale;
}

// Rs 单位、c = 1：omega 的量纲是 1/长度，omega*r 就是 v/c
float OmegaKepler(float Radius, float Rs)
{
    return sqrt(Rs / max((2.0 * Radius - 3.0 * Rs) * Radius * Radius, 1e-9));
}

// 截面轮廓：k * x^a * (1-x)^b
float Shape(float x, float Alpha, float Beta)
{
    float k = pow(Alpha + Beta, Alpha + Beta) / (pow(Alpha, Alpha) * pow(Beta, Beta));
    return k * pow(max(x, 0.0), Alpha) * pow(max(1.0 - x, 0.0), Beta);
}

// 盘系基：列向量为盘系的 x / y / z 在世界系里的表示
mat3 DiskBasis(vec3 n)
{
    vec3 y = normalize(n);
    vec3 t = (abs(y.x) < 0.9) ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0);
    vec3 x = normalize(cross(t, y));
    vec3 z = cross(x, y);
    return mat3(x, y, z);
}

// ---------------------------------------------------------------- 盘的着色
// 位置与方向都已在盘系；rIn / rOut / Thin / Rs 都是 Rs 单位；CamR 是相机半径（Rs）
vec4 DiskColor(vec4 BaseColor, float StepLength, vec3 RayPos, vec3 LastRayPos, vec3 RayDir,
               float Rs, float rIn, float rOut, float Thin, float CamR, float ShiftMax)
{
    float PosR  = length(RayPos.xz);
    float PosY  = RayPos.y;
    float LPosY = LastRayPos.y;

    // [保留] 解析穿越采样：跨过盘面就在盘内强行采一次。抖动项取 0，直接采交点。
    if (LPosY * PosY < 0.0)
    {
        vec3 CPoint = (-RayPos * LPosY + LastRayPos * PosY) / (PosY - LPosY);
        RayPos   = CPoint;
        StepLength = length(RayPos - LastRayPos);
        PosR = length(RayPos.xz);
        PosY = RayPos.y;
    }

    vec4 Color = vec4(0.0);

    if (abs(PosY) < Thin && PosR < rOut && PosR > rIn)
    {
        // 大半径盘按 5Rs 分段收厚度；rOut = 12Rs > 9Rs 时这一段会生效
        float EffectiveRadius = 1.0 - ((PosR - rIn) / (rOut - rIn) * 0.5);
        if ((rOut - rIn) > 9.0 * Rs)
        {
            if (PosR < 5.0 * Rs + rIn)
            {
                EffectiveRadius = 1.0 - ((PosR - rIn) / (9.0 * Rs) * 0.5);
            }
            else
            {
                EffectiveRadius = 1.0 - (0.5 / 0.9 * 0.5 + ((PosR - rIn) / (rOut - rIn) -
                                   5.0 * Rs / (rOut - rIn)) / (1.0 - 5.0 * Rs / (rOut - rIn)) * 0.5);
            }
        }

        // 第二项没有 abs，是原文的写法（给下半侧的稀薄气体留通道），照抄
        if ((abs(PosY) < Thin * Shape(EffectiveRadius, 4.0, 0.9)) ||
            (PosY < Thin * (1.0 - 5.0 * pow(2.0 * (1.0 - EffectiveRadius), 2.0))))
        {
            float AngularVelocity  = OmegaKepler(PosR, Rs);
            float HalfPiTimeInside = PI / OmegaKepler(3.0 * Rs, Rs);

            float SpiralTheta = 12.0 * 2.0 / sqrt(3.0) * (atan(sqrt(max(0.6666666 * (PosR / Rs) - 1.0, 0.0))));
            float InnerTheta  = PI / HalfPiTimeInside * uDiskTime;
            float PosThetaForInnerCloud = Vec2ToTheta(RayPos.zx, vec2(cos(0.666666 * InnerTheta), sin(0.666666 * InnerTheta)));
            float PosTheta              = Vec2ToTheta(RayPos.zx, vec2(cos(-SpiralTheta), sin(-SpiralTheta)));

            // 温度：形状项里带 max(Rs/PosR, 0.10) 的 10Rs 截断（原文如此）.
            //   Tpeak 必须在 pow 外面：原文放进 pow 的是 diskA（T^4 量级），不是温度本身.
            //   0.0566528 = (36/49)^3 * (1 - 6/7)，是峰值 r = 49/36*rIn 处的形状值.
            float TempShape = pow(max(Rs / PosR, 0.10), 3.0) * max(1.0 - sqrt(rIn / PosR), 0.000001);
            float DiskTemperature = uDiskTpeak * pow(TempShape / 0.0566528, 0.25);

            vec3  CloudVelocity    = cross(vec3(0.0, 1.0, 0.0), RayPos) * AngularVelocity;
            float RelativeVelocity = dot(-RayDir, CloudVelocity);
            float Dopler = sqrt((1.0 + RelativeVelocity) / max(1.0 - RelativeVelocity, 1e-4));

            float RedShift = Dopler * sqrt(max(1.0 - Rs / PosR, 0.000001))
                                    / sqrt(max(1.0 - Rs / CamR, 0.000001));

            float Density           = 0.0;
            float Thick             = 0.0;
            float VerticalMixFactor = 0.0;
            float DustColor         = 0.0;

            float RotPosR = PosR / Rs + 0.3 * sqrt(3.0) / 3.0 / sqrt(3.0) / Rs * uDiskTime;
            float YScale  = min(Rs, Thin / 0.1);

            vec4 Color0 = vec4(0.0);

            Density = Shape(EffectiveRadius, 4.0, 0.9);
            if (abs(PosY) < Thin * Density)
            {
                Thick = Thin * Density * (0.4 + 0.6 * SoftSaturate(
                        GenerateAccretionDiskNoise(vec3(1.5 * PosTheta, RotPosR, 1.0), 1, 3, 80.0)));
                VerticalMixFactor = max(0.0, (1.0 - abs(PosY) / Thick));
                Density *= 0.7 * VerticalMixFactor * Density;
                Color0   = vec4(GenerateAccretionDiskNoise(vec3(1.0 * RotPosR, 1.0 * PosY / YScale, 0.5 * PosTheta), 3, 6, 80.0));

                // 角度接缝：±pi 附近在 PosTheta 与 2pi+PosTheta 之间过渡
                if (PosTheta + PI < 0.1 * PI)
                {
                    Color0 *= (PosTheta + PI) / (0.1 * PI);
                    Color0 += (1.0 - ((PosTheta + PI) / (0.1 * PI))) *
                              vec4(GenerateAccretionDiskNoise(vec3(1.0 * RotPosR, 1.0 * PosY / YScale, 0.5 * (2.0 * PI + PosTheta)), 3, 6, 80.0));
                }

                Color0.xyz *= Density * 1.4 * (0.2 + 0.8 * VerticalMixFactor + (0.8 - 0.8 * VerticalMixFactor) *
                              GenerateAccretionDiskNoise(vec3(RotPosR, 1.5 * PosTheta, PosY / YScale), 1, 3, 80.0));
                Color0.a   *= Density;
            }

            // 盘面外那一层稀薄气体（原文的 distcol）
            if (abs(PosY) < Thin * (1.0 - 5.0 * pow(2.0 * (1.0 - EffectiveRadius), 2.0)))
            {
                DustColor = max(1.0 - pow(PosY / (Thin * max(1.0 - 5.0 * pow(2.0 * (1.0 - EffectiveRadius), 2.0), 0.0001)), 2.0), 0.0)
                          * GenerateAccretionDiskNoise(vec3(1.5 * fract((1.5 * PosThetaForInnerCloud + PI / HalfPiTimeInside * uDiskTime) / 2.0 / PI) * 2.0 * PI,
                                                            PosR / Rs, PosY / YScale), 0, 6, 80.0);
                Color0 += 0.02 * vec4(vec3(DustColor), 0.2 * DustColor)
                        * sqrt(max(1.0001 - RayDir.y * RayDir.y, 0.0)) * min(1.0, Dopler * Dopler);
            }

            Color = Color0;
            Color *= 1.0 + 20.0 * exp(-10.0 * (PosR - rIn) / (rOut - rIn));   // 内侧加密度

            float BrightWithoutRedshift = 4.5 * pow(DiskTemperature / uDiskTpeak, 4.0);
            if (DiskTemperature > 1000.0)
            {
                DiskTemperature = max(1000.0, DiskTemperature * RedShift * Dopler * Dopler);
            }
            DiskTemperature = min(100000.0, DiskTemperature);

            Color.xyz *= BrightWithoutRedshift * min(1.0, 1.8 * (rOut - PosR) / (rOut - rIn)) *
                         KelvinToRgb(DiskTemperature / exp((PosR - rIn) / (0.6 * (rOut - rIn))));
            Color.xyz *= min(ShiftMax, RedShift) * min(ShiftMax, Dopler);

            RedShift = min(RedShift, ShiftMax);
            Color.xyz *= pow(max(1.0 - (1.0 - min(1.0, RedShift)) * (PosR - rIn) / (rOut - rIn), 0.0), 9.0);
            Color.xyz *= min(1.0, 1.0 + 0.5 * ((PosR - rIn) / rIn + rIn / max(PosR - rIn, 1e-3)) - max(1.0, RedShift));

            Color *= StepLength / Rs;
            Color *= uDiskIntensity;
        }
    }

    return BaseColor + Color * (1.0 - BaseColor.a);
}

// ---------------------------------------------------------------- 步进

void TraceRay(vec3 Origin, vec3 Dir, out vec4 Acc, out vec3 OutDir, out bool Captured)
{
    const float Rs   = 1.0;              // 一切都在 Rs 单位下
    float rIn  = uDiskInnerRs;
    float rOut = uDiskOuterRs;
    float Thin = uDiskThinRs;
    float CamR = length(Origin);

    vec3  Pos     = Origin;
    vec3  Vel     = normalize(Dir);
    vec3  LastPos = Pos;
    float LastR   = length(Pos);
    float StepLength = 0.0;

    Acc      = vec4(0.0);
    Captured = false;
    OutDir   = Vel;

    for (int i = 0; i < MAX_STEPS; i++)
    {
        if (i >= uMaxSteps)
            break;

        float D = length(Pos);

        // 逃逸：够远、在远离、且已经走了足够多步
        if (D > 2.5 * rOut && D > LastR && i > 50)
            break;

        // 捕获：原文是 0.1*Rs
        if (D < 0.1 * Rs)
        {
            Captured = true;
            break;
        }

        if (D > uEscape)
            break;

        Acc = DiskColor(Acc, StepLength, Pos, LastPos, Vel, Rs, rIn, rOut, Thin, CamR, uShiftMax);

        if (Acc.a > 0.99)
            break;

        // 原文在这里记上一位置与上一距离
        LastPos = Pos;
        LastR   = D;

        vec3  NHat         = Pos / D;
        float CosTheta     = length(cross(NHat, Vel));
        float DeltaPhiRate = -1.0 * CosTheta * CosTheta * CosTheta * (1.5 * Rs / D);

        float RayStep = 0.15 + 0.25 * min(max(0.0, 0.5 * (0.5 * D / max(10.0 * Rs, rOut) - 1.0)), 1.0);
        // 首步步长抖动（原文 492 行）：只有首步随机，后续步长仍连续
        if (i == 0)
            RayStep *= max(RandomStep(gl_FragCoord.xy, fract(uFrame * 0.618)), 0.05);


        if (D >= 2.0 * rOut)
        {
            RayStep *= D;
        }
        else if (D >= 1.0 * rOut)
        {
            RayStep *= (Rs * (2.0 * rOut - D) + D * (D - rOut)) / rOut;
        }
        else
        {
            RayStep *= min(Rs, D);
        }

        float DeltaPhi = RayStep / D * DeltaPhiRate;
        Vel = normalize(Vel + (DeltaPhi + DeltaPhi * DeltaPhi * DeltaPhi / 3.0) *
              cross(cross(Vel, NHat), Vel) / max(CosTheta, 1e-5));

        Pos += Vel * RayStep;
        StepLength = RayStep;
    }

    OutDir = Vel;
}

// ---------------------------------------------------------------- 主函数

void main()
{
    // 全屏：用窗口像素重建 NDC（与 5.0 一致，不依赖 vUV）
    // 像素内抖动（原文 442 行）：每帧把采样点错开半像素，配合 TAA 做超采样
    vec2 jit = (vec2(RandomStep(gl_FragCoord.xy, fract(uFrame * 0.618 + 0.5)),
                     RandomStep(gl_FragCoord.xy, fract(uFrame * 0.618))) - 0.5) * 2.0 / uScreenSize;
    vec2 ndc = (gl_FragCoord.xy + jit * uScreenSize) / uScreenSize * 2.0 - 1.0;
    vec4 world = invViewProj * vec4(ndc, 1.0, 1.0);
    vec3 dirW  = normalize(world.xyz / world.w - camPos);

    vec3 originW = (camPos - uHolePos) / uWorldRs;

    // 相机像差：局部方向到坐标方向，径向分量乘 sqrt(1 - Rs/r)，见 M2 文档 §4
    float r0 = length(originW);
    if (r0 > 1.0)
    {
        vec3  rHat = originW / r0;
        float s    = sqrt(max(1.0 - 1.0 / r0, 1e-4));
        dirW = normalize(dirW + rHat * dot(rHat, dirW) * (s - 1.0));
    }

    mat3 B  = DiskBasis(uDiskNormal);
    mat3 Bt = transpose(B);

    vec3 o = Bt * originW;
    vec3 d = Bt * dirW;

    vec4 acc;
    vec3 bent;
    bool captured;
    TraceRay(o, d, acc, bent, captured);

    vec3 skyDir = B * bent;
    vec3 bg = captured ? vec3(0.0) : texture(envMap, dirToEquirect(skyDir)).rgb;

    vec3 cur = bg * (1.0 - acc.a) + acc.rgb;

        // 原文 BufferA 524-533，逐字照抄：套 bloom 前先逆处理一遍。
    //   他的复合链后面有 pow(x, 0.7/2.2)，两者是一对；我们缺了前半段，
    //   暗部噪声就被放大了十几倍。
    cur = clamp(cur, vec3(0.0), vec3(0.9999));          // 护栏：原文对 x>1 会 log(负数) = NaN
    float colorRFactor = 3.0 * cur.r / max(cur.g + cur.g + cur.b, 1e-4);
    float colorGFactor = 3.0 * cur.g / max(cur.g + cur.g + cur.b, 1e-4);
    float colorBFactor = 3.0 * cur.b / max(cur.g + cur.g + cur.b, 1e-4);

    float bloomMax = 12.0;
    cur.r = min(-4.0 * log(1.0 - pow(cur.r, 2.2)), bloomMax * colorRFactor);
    cur.g = min(-4.0 * log(1.0 - pow(cur.g, 2.2)), bloomMax * colorGFactor);
    cur.b = min(-4.0 * log(1.0 - pow(cur.b, 2.2)), bloomMax * colorBFactor);

    if (uBlendWeight < 0.999)
    {
        vec3 prev = texture(uPrevFrame, gl_FragCoord.xy / uScreenSize).rgb;
        cur = mix(prev, cur, uBlendWeight);
    }
    FragColor = vec4(cur, 1.0);
}
