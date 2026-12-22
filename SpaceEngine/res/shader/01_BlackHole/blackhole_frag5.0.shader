#version 330 core
in vec2 vUV;
out vec4 FragColor;

uniform sampler2D envMap;
uniform mat4  invViewProj;
uniform vec3  camPos;

// ---- 透镜 ----
uniform float uRs;
uniform float uGM;
uniform float uStep;
uniform float uEscape;
uniform int   uMaxSteps;

// ---- 吸积盘（体积）----
uniform float uDiskInnerRs;
uniform float uDiskOuterRs;
uniform float uDiskTime;
uniform float uDiskIntensity;
uniform float uTwist;
uniform float uDiskThickness;    // 盘厚（Rs 为单位）
uniform float uSigma;            // 吸收系数（控制通透度）
uniform float uDustLo;           // 尘埃窗口下界（fbm 值域 [0,1]）
uniform float uDustHi;           // 尘埃窗口上界
uniform float uDustPower;        // 尘埃锐度
uniform float uDiskDrift;        // [M2-b1] 盘的径向内流速度（Rs 每秒，正 = 向内）.
uniform float uDiskTpeak;        // [M2-b2] 峰值色温（K），整盘色调的总旋钮.
uniform float uShiftMax;         // [M2-b2] 红移/多普勒的亮度增益上限，防止过曝.


#define MAX_STEPS 1024
#define PI 3.14159265359

const vec3 COLOR_OUT = vec3(0.4, 0.02, 0.0);   // 第 2 章的三档
const vec3 COLOR_MID = vec3(1.0, 0.45, 0.05);
const vec3 COLOR_IN  = vec3(0.7, 0.85, 1.0);

vec2 dirToEquirect(vec3 d)
{
    return vec2(atan(d.z, d.x) / (2.0 * PI) + 0.5,
                asin(clamp(d.y, -1.0, 1.0)) / PI + 0.5);
}

// [精确] 乘 1.5*cos^2(theta)：旧式有效曲率 GM*cos(theta)/r^2，
//   精确类光测地线（u'' + u = 3M u^2）是 3M*cos^3(theta)/r^2，比值恰为 1.5*cos^2(theta)（GM = Rs）.
// [旧式留档] vec3 Accel(vec3 p)
// {
//     float r2 = max(dot(p, p), 1e-8);
//     return -uGM * p / (r2 * sqrt(r2));
// }
vec3 Accel(vec3 p, vec3 v)
{
    float r2 = max(dot(p, p), 1e-8);
    vec3  c  = cross(p, v);           // |p x v|，单位速度下等于冲击参数
    float f  = 1.5 * dot(c, c) / r2;  // = 1.5*cos^2(theta)
    return -uGM * f * p / (r2 * sqrt(r2));
}

// ---- 3D 噪声：Z 方向取模做角度周期，消掉接缝 ----
float hash3D(vec3 p)
{
    p = fract(p * vec3(443.897, 441.423, 437.195));
    p += dot(p, p.yzx + 19.19);
    return fract((p.x + p.y) * p.z);
}

float noise3D(vec3 p, float periodZ)
{
    vec3 i = floor(p);
    vec3 f = fract(p);
    vec3 u = f * f * (3.0 - 2.0 * f);

    float iz0 = mod(i.z, periodZ);
    float iz1 = mod(i.z + 1.0, periodZ);

    float n000 = hash3D(vec3(i.x,       i.y,       iz0));
    float n100 = hash3D(vec3(i.x + 1.0, i.y,       iz0));
    float n010 = hash3D(vec3(i.x,       i.y + 1.0, iz0));
    float n110 = hash3D(vec3(i.x + 1.0, i.y + 1.0, iz0));
    float n001 = hash3D(vec3(i.x,       i.y,       iz1));
    float n101 = hash3D(vec3(i.x + 1.0, i.y,       iz1));
    float n011 = hash3D(vec3(i.x,       i.y + 1.0, iz1));
    float n111 = hash3D(vec3(i.x + 1.0, i.y + 1.0, iz1));

    return mix(mix(mix(n000, n100, u.x), mix(n010, n110, u.x), u.y),
               mix(mix(n001, n101, u.x), mix(n011, n111, u.x), u.y), u.z);
}

float fbm3D(vec3 p, float periodZ)
{
    float sum = 0.0;
    float amp = 0.5;
    float freq = 6.0;
    float curPeriod = periodZ;

    for (int i = 0; i < 5; i++)
    {
        sum += amp * noise3D(p * freq, curPeriod);
        freq *= 2.0;
        amp  *= 0.5;
        curPeriod *= 2.0;
    }

    //return sum / 0.9375;          // 归一化到 [0,1]
    return sum / 0.96875;         // 5 个倍频的幅值之和的一半，归一化到 [0,1]
}

// [M2-b2] 黑体色温到 RGB 的指数拟合（原文最终版，含 1000K 以下的亮度滚降）.
vec3 BlackBodyRGB(float T)
{
    if (T < 400.01)
        return vec3(0.0);
    float f = (T - 6500.0) / (6500.0 * T * 2.2);
    vec3  c = vec3(exp(2.05539304e4 * f), exp(2.63463675e4 * f), exp(3.30145739e4 * f));
    float m = 1.0 / max(max(c.r, c.g), c.b);
    if (T < 1000.0)
        m *= (T - 400.0) / 600.0;
    return c * m;
}

// ---- 采样盘的体积：density 用于吸收，emission 用于发光 ----
void SampleDiskVolume(vec3 p, vec3 rayDir, out float density, out vec3 emission)
{
    density  = 0.0;
    emission = vec3(0.0);

    float rIn  = uDiskInnerRs * uRs;
    float rOut = uDiskOuterRs * uRs;

    float rXZ = length(p.xz);
    if (rXZ < rIn || rXZ > rOut)
        return;

    // 径向淡出（两端）
    float radialFade = smoothstep(rIn, rIn * 1.15, rXZ) *
                       (1.0 - smoothstep(rOut * 0.8, rOut, rXZ));
    if (radialFade <= 0.0)
        return;

    // 内厚外薄：H = thick * log2(2.3 - rT)，二次拟合（最大偏差 0.3%）
    float rT = clamp((rXZ - rIn) / (rOut - rIn), 0.0, 1.0);
    float hScale = 1.2016 - 0.5925 * rT - 0.2306 * rT * rT;
    float H = uDiskThickness * uRs * hScale;

    // 垂直剖面：与 exp 在 |y|=H 处对齐的二次剖面（0.607），无超越函数
    float q = (p.y * p.y) / (4.52 * H * H);
    float verticalGaussian = max(0.0, 1.0 - q);
    verticalGaussian *= verticalGaussian;

    float baseDensity = verticalGaussian * radialFade;
    if (baseDensity < 0.001)
        return;                    // 廉价早退：约 97% 的步在这里就返回

    // [M2-b1] 相位：静态螺旋 + 径向内流. 角度方向不再随时间变，只让半径漂移；
    //   螺旋形状使径向速度恒定时，视在角速度等于该处的开普勒角速度，
    //   因此差速自转不会把纹理拧成丝. 13.8564065 = 12*2/sqrt(3)，2/3 = 0.6666667.
    // [旧式留档] 刚性自转 + 1/r^3 静态扭曲 + 径向慢漂移：
    //   float staticTwist = uTwist * pow(uRs / rXZ, 3.0);
    //   float spiralAngle = theta - staticTwist - uDiskTime;
    //   vec3 dustCoord = vec3(rXZ * 1.7 + uDiskTime * 0.07, p.y * 4.0, fract(spiralAngle / (2.0*PI)) * 10.0);
    float theta  = atan(p.z, p.x);
    float rDrift = rXZ + uDiskDrift * uDiskTime;
    float spiral = 13.8564065 * atan(sqrt(max(0.6666667 * rDrift / uRs - 1.0, 0.0)));

    float basePeriod = 10.0;
    float normalizedAngle = fract((theta - spiral) / (2.0 * PI));
    vec3 dustCoord = vec3(rDrift * 1.7,
                          p.y * 4.0,
                          normalizedAngle * basePeriod);

    float f = fbm3D(dustCoord, basePeriod);
    float dustVal = pow(clamp((f - uDustLo) / max(uDustHi - uDustLo, 1e-4), 0.0, 1.0), uDustPower);
    if (dustVal <= 0.0)
        return;

    density = baseDensity * dustVal;

    // [M2-b2] 温度 + 红移：亮度与色偏都由"温度"这一个标量驱动.
    //   旧的三色 mix、pow(doppler,4.5)、往固定蓝/红两色 mix 全部退场（见下方留档）.
    //   T 取标准薄盘形状：T 正比于 [ (rIn/r)^3 * (1 - sqrt(rIn/r)) ]^(1/4)，
    //   峰值在 r = (49/36)*rIn. 0.0566528 = (36/49)^3 * (1 - 6/7) 是峰值处的归一化常数.
    //   [旧式留档] 三色 mix + doppler^4.5 + 固定蓝/红混色，见 git 或本次修改前的版本.
    float xr = rIn / rXZ;
    float T  = uDiskTpeak * sqrt(sqrt(max(xr * xr * xr * (1.0 - sqrt(xr)), 0.0) / 0.0566528));

    //   开普勒角速度（Rs = 1 单位）：omega = sqrt(Rs / ((2r - 3Rs) r^2))，照抄原文.
    vec3  radialDir  = normalize(vec3(p.x, 0.0, p.z));
    vec3  tangentDir = cross(vec3(0.0, 1.0, 0.0), radialDir);
    float omega      = sqrt(uRs / max((2.0 * rXZ - 3.0 * uRs) * rXZ * rXZ, 1e-6));
    vec3  gasVel     = tangentDir * (omega * rXZ);          // 线速度，c = 1 单位

    float vre = dot(-rayDir, gasVel);
    float dop = sqrt((1.0 + vre) / max(1.0 - vre, 1e-3));   // 多普勒因子
    float rCam = length(camPos) / uRs;
    float grv  = sqrt(max(1.0 - uRs / rXZ, 1e-3)) / sqrt(max(1.0 - uRs / max(rCam, 1e-3), 1e-3));
    float redshift = dop * grv;                             // 总红移

    //   亮度用红移前的 T（陡谱 T^4）；色温用红移后的 T，再叠一个纯观感的径向指数衰减.
    float tr     = T / uDiskTpeak;
    float bright = 4.5 * tr * tr * tr * tr;
    float Tcol   = max(1000.0, T * redshift * dop) * exp(-(rXZ - rIn) / (0.6 * (rOut - rIn)));

    float intensity = uDiskIntensity * dustVal * bright
                    * min(uShiftMax, redshift) * min(uShiftMax, dop);
    emission = BlackBodyRGB(Tcol) * intensity;
}

// outDisk：rgb 累积发光，a 累积不透明度（发射-吸收模型）
vec3 TraceRay(vec3 origin, vec3 dir, out float minDist, out vec4 outDisk)
{
    float h = uStep * uRs;

    vec3 pos = origin;
    vec3 vel = normalize(dir);
    minDist = 1e10;
    outDisk = vec4(0.0);

    for (int i = 0; i < MAX_STEPS; i++)
    {
        if (i >= uMaxSteps)
            break;

        float d = length(pos);
        minDist = min(minDist, d);
        // 命中视界立即结束：不退出的话光线会穿过 r=0、方向被加速度打乱，
        //   再从里面飞出来穿一次盘，影子内壁全是乱掉的盘发光（椒盐）.
        if (d < uRs * 0.999)
        {
            minDist = 0.0;
            break;
        }

        if (d > uEscape)
            break;

        float step = h;
        if (d < 5.0 * uRs)
            step = max(h * (d / (5.0 * uRs)) * 0.25, 0.01 * uRs);
        else
            step = min(h * (d / (5.0 * uRs)), 1.0 * uRs);

        // ---- 体积采样（每步一次，内部有廉价早退）----
        float dens = 0.0;
        vec3  emis = vec3(0.0);
        SampleDiskVolume(pos, vel, dens, emis);

        if (dens > 0.0)
        {
            float a = 1.0 - exp(-uSigma * dens * step);   // 这一步挡住多少
            float T = 1.0 - outDisk.a;                    // 还剩多少透射
            outDisk.rgb += T * a * emis;
            outDisk.a   += T * a;
        }

        // ---- RK4 ----
        // 曲率因子依赖速度，中间步的速度也要跟着推
        vec3 a1 = Accel(pos,                                         vel);
        vec3 a2 = Accel(pos + vel * step * 0.5,                      vel + a1 * step * 0.5);
        vec3 a3 = Accel(pos + (vel + a1 * step * 0.5) * step * 0.5,  vel + a2 * step * 0.5);
        vec3 a4 = Accel(pos + (vel + a2 * step) * step,              vel + a3 * step);

        vel = normalize(vel + (a1 + 2.0 * a2 + 2.0 * a3 + a4) * step / 6.0);
        pos = pos + vel * step;
    }

    return vel;
}

void main()
{
    vec4 clip  = vec4(vUV * 2.0 - 1.0, 1.0, 1.0);
    vec4 world = invViewProj * clip;
    vec3 dir   = normalize(world.xyz / world.w - camPos);

    float minDist = 0.0;
    vec4  disk    = vec4(0.0);
    vec3 bentDir  = TraceRay(camPos, dir, minDist, disk);

    vec3 bg = (minDist < uRs) ? vec3(0.0)
                              : texture(envMap, dirToEquirect(bentDir)).rgb;

    FragColor = vec4(bg * (1.0 - disk.a) + disk.rgb, 1.0);
}