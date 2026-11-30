#version 330 core
in vec2 vUV;
out vec4 FragColor;

uniform samplerCube envCube;
uniform sampler2D   uDeflTex;    // N x 1 的偏折表（R32F，按 log(b/bcrit) 等距）

uniform vec3  uHolePos;          // 黑洞世界位置
uniform float uWorldRs;          // 世界单位的 Rs（着色器内部按 Rs = 1 工作）
uniform vec2  uScreenSize;       // 窗口像素尺寸

uniform float uBcrit;            // 临界冲击参数（Rs 单位）
uniform float uTableMinRs;       // 表下界（Rs 单位）= bcrit * 1.05，避开发散点
uniform float uAlphaMax;         // 偏折上限（弧度），防止 1 - alpha*perp 折叠
uniform float uLogRange;         // log(表上界 / bcrit)
uniform float uTableMaxRs;       // 表上界（Rs 单位）
uniform float uMarchRs;          // b 小于此值做数值步进
uniform float uBlend0;           // 与表值交接的过渡带下界
uniform float uBlend1;           // 过渡带上界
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

vec3 Accel(vec3 p)
{
    float r2 = max(dot(p, p), 1e-8);
    return -uGM * p / (r2 * sqrt(r2));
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
    float freq = 3.0;
    float curPeriod = periodZ;

    for (int i = 0; i < 4; i++)
    {
        sum += amp * noise3D(p * freq, curPeriod);
        freq *= 2.0;
        amp  *= 0.5;
        curPeriod *= 2.0;
    }

    return sum / 0.9375;          // 归一化到 [0,1]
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

    // 噪声坐标（照第 2 章）
    float theta = atan(p.z, p.x);
    float staticTwist = uTwist * pow(uRs / rXZ, 3.0);
    float spiralAngle = theta - staticTwist - uDiskTime;

    float basePeriod = 10.0;
    float normalizedAngle = fract(spiralAngle / (2.0 * PI));
    vec3 dustCoord = vec3(rXZ * 1.7 + uDiskTime * 0.07,
                          p.y * 4.0,
                          normalizedAngle * basePeriod);

    float f = fbm3D(dustCoord, basePeriod);
    float dustVal = pow(clamp((f - uDustLo) / max(uDustHi - uDustLo, 1e-4), 0.0, 1.0), uDustPower);
    if (dustVal <= 0.0)
        return;

    density = baseDensity * dustVal;

    // ---- 着色 ----
    float t = clamp(1.0 - (rXZ - rIn) / (rOut - rIn), 0.0, 1.0);

    vec3 diskColor;
    if (t < 0.5)
    {
        float k = t * 2.0;
        k = k * k * (3.0 - 2.0 * k);
        diskColor = mix(COLOR_OUT, COLOR_MID, k);
    }
    else
    {
        float k = (t - 0.5) * 2.0;
        k = k * k * (3.0 - 2.0 * k);
        diskColor = mix(COLOR_MID, COLOR_IN, k);
    }

    // ---- 多普勒（第 2 章的线性平替）----
    vec3 radialDir  = normalize(vec3(p.x, 0.0, p.z));
    vec3 tangentDir = cross(vec3(0.0, 1.0, 0.0), radialDir);
    float omega     = 0.08;
    float gasSpeed  = omega * rIn * pow(rIn / rXZ, 0.5);
    vec3  gasVel    = tangentDir * gasSpeed;

    float v_rel = dot(-rayDir, gasVel);
    float doppler = clamp(1.0 + v_rel * 2.0, 0.01, 2.0);

    float intensity = pow(t, 1.5) * uDiskIntensity * dustVal;
    if (doppler > 1.0)
        intensity *= pow(doppler, 4.5);
    else
        intensity *= pow(max(0.07, doppler), 4.0);

    vec3 blueShift = vec3(0.2, 0.25, 1.0);
    vec3 redShift  = vec3(0.4, 0.0, 0.0);
    float shiftAmount = clamp((doppler - 1.0) * 1.2, -1.0, 1.0);
    if (shiftAmount > 0.0)
        diskColor = mix(diskColor, blueShift, shiftAmount * 2.3);
    else
        diskColor = mix(diskColor, redShift, -shiftAmount * 2.0);

    emission = diskColor * intensity;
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
        vec3 a1 = Accel(pos);
        vec3 a2 = Accel(pos + vel * step * 0.5);
        vec3 a3 = Accel(pos + (vel + a1 * step * 0.5) * step * 0.5);
        vec3 a4 = Accel(pos + (vel + a2 * step) * step);

        vel = normalize(vel + (a1 + 2.0 * a2 + 2.0 * a3 + a4) * step / 6.0);
        pos = pos + vel * step;
    }

    return vel;
}

void main()
{
    // 全屏：用窗口像素重建 NDC（不依赖 vUV，视口怎么裁都不影响）
    vec2 ndc   = gl_FragCoord.xy / uScreenSize * 2.0 - 1.0;
    vec4 world = invViewProj * vec4(ndc, 1.0, 1.0);
    vec3 dirW  = normalize(world.xyz / world.w - camPos);

    // Rs 单位、黑洞在原点
    vec3 origin = (camPos - uHolePos) / uWorldRs;

    // 冲击参数：光线到原点的最近距离
    float b = length(cross(origin, dirW));

    // 最近点在相机的哪一侧：tClosest <= 0 表示光线正在远离黑洞。
    //  此时不能做透镜 —— 否则会按"直线到原点的距离"对称地弯折天空，
    //  在反方向上画出一个镜像黑洞（转头能看到第二个黑洞就是这个原因）。
    float tClosest    = -dot(origin, dirW);
    bool  approaching = (tClosest > 0.0);


    // ---- 偏折：查表；表外（很远）用弱场解析；远离黑洞时为 0 ----
    //  表的下界是 bcrit * 1.05：b 趋近 bcrit 时偏折对数发散，积分器给不出稳定值。
    //  上限 uAlphaMax 防止 alpha 过大把 1 - alpha*perp 折叠成"闪动的亮环"。
    float alpha = 0.0;
    if (approaching)
    {
        if (b < uTableMaxRs)
        {
            float u = clamp(log(b / uTableMinRs) / uLogRange, 0.0, 1.0);
            alpha = textureLod(uDeflTex, vec2(u, 0.5), 0.0).r;
        }
        else
        {
            alpha = 2.0 * uRs / b;
        }

        alpha = min(alpha, uAlphaMax);
    }

    // 最近点方向，光线被拉向黑洞的一侧。
    //  必须在 b 很小时跳过 normalize：此时 origin + dirW*tClosest 长度趋近 0，
    //  normalize 会给出 NaN，而 NaN * 0 仍是 NaN（会把 dirW 一起污染成黑点）。
    vec3 perp = vec3(0.0);
    if (approaching && b > 1e-4)
        perp = normalize(origin + dirW * tClosest);

    vec3 bentTable = normalize(dirW - alpha * perp);

    // ---- 近场：数值步进（盘与它的次级像），与表值按 b 交接 ----
    //  绝不能"先判影子再返回"：穿过影子前方的那段盘（近侧）是可见的，
    //  提前 return 会把它整段抹掉 —— 表现就是"盘被黑球啃掉一块"。
    vec4 disk     = vec4(0.0);
    vec3 bent     = bentTable;
    bool captured = (approaching && b < uBcrit);   // 兜底；下面的步进会给出更准的判据

    if (approaching && b < uMarchRs)
    {
        // 把起点推到逃逸球面上：相机在 30 Rs 之外时，步进不该在起点就退出
        vec3  marchOrigin = origin;
        float r0 = length(origin);
        if (r0 > uEscape)
        {
            // 推到的球面必须比 uEscape 略小：正好落在球面上时，首步 length(pos) 会因取整
            //  略大于 uEscape，TraceLoop 第一步就退出，那段盘完全不发光 —— 逐像素随机，表现为椒盐渣
            float rEsc = uEscape * 0.999;
            float oc   = dot(origin, dirW);
            float disc = max(oc * oc - (r0 * r0 - rEsc * rEsc), 0.0);
            marchOrigin = origin + dirW * (-oc - sqrt(disc));
        }

        float minDist = 0.0;
        vec3  bentMarch = TraceRay(marchOrigin, dirW, minDist, disk);

        float w = smoothstep(uBlend0, uBlend1, b);
        bent = normalize(mix(bentMarch, bentTable, w));
        captured = (minDist < uRs);
    }

    // 显式 LOD 0：洞附近 bent 逐像素剧变，隐式导数会把天空采到最粗的 mip，
    //  表现为洞周围一大块暗斑，且随镜头转动不断变化。
    vec3 bg = captured ? vec3(0.0) : textureLod(envCube, bent, 0.0).rgb;
    
    FragColor = vec4(bg * (1.0 - disk.a) + disk.rgb, 1.0);
    //FragColor = vec4(vec3(min(b / 10.0, 1.0)), 1.0);
    //FragColor = vec4(vec3(alpha), 1.0);
    //FragColor = vec4(1.0, 0.0, 1.0, 1.0);
}