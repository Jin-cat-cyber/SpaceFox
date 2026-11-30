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

// ---- 吸积盘 ----
uniform float uDiskInnerRs;     // 内缘，以 Rs 为单位
uniform float uDiskOuterRs;     // 外缘
uniform float uDiskTime;        // 秒
uniform float uDiskIntensity;   // 亮度总标定
uniform float uTwist;           // 静态螺旋扭曲强度

#define MAX_STEPS 1024
#define PI 3.14159265359

const vec3 COLOR_OUT = vec3(0.5, 0.1, 0.0);   // 外缘暗红
const vec3 COLOR_MID = vec3(1.0, 0.6, 0.2);   // 中段橙
const vec3 COLOR_IN  = vec3(0.8, 0.9, 1.0);   // 内侧蓝白

// 等距柱状投影：方向到 UV
vec2 dirToEquirect(vec3 d)
{
    return vec2(atan(d.z, d.x) / (2.0 * PI) + 0.5,
                asin(clamp(d.y, -1.0, 1.0)) / PI + 0.5);
}

// 引力加速度：a(x) = -GM * x / |x|^3，黑洞在原点
vec3 Accel(vec3 p)
{
    float r2 = max(dot(p, p), 1e-8);
    float r  = sqrt(r2);
    return -uGM * p / (r2 * r);
}

// ---- 噪声：只在 UV 的 y（角度）方向周期化，用来消掉 atan 的接缝 ----
float hash21(vec2 p)
{
    p = fract(p * vec2(443.897, 441.423));
    p += dot(p, p.yx + 19.19);
    return fract((p.x + p.y) * p.x);
}

float noisePeriodicY(vec2 p, float period)
{
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);          // smoothstep 插值，一阶连续

    float y0 = mod(i.y, period);
    float y1 = mod(i.y + 1.0, period);

    float a = hash21(vec2(i.x,       y0));
    float b = hash21(vec2(i.x + 1.0, y0));
    float c = hash21(vec2(i.x,       y1));
    float d = hash21(vec2(i.x + 1.0, y1));

    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbmPeriodicY(vec2 p, float period)
{
    float sum  = 0.0;
    float amp  = 0.5;
    float freq = 1.0;
    float curPeriod = period;

    for (int i = 0; i < 4; i++)
    {
        sum += amp * noisePeriodicY(p * freq, curPeriod);
        freq *= 2.0;
        amp *= 0.5;
        curPeriod *= 2.0;                     // 频率翻倍，周期同步翻倍
    }

    return sum / 0.9375;                      // 归一化（0.5+0.25+0.125+0.0625）
}

// ---- 吸积盘着色 ----
vec4 GetAccretionDiskColor(vec3 hitPos)
{
    float rIn  = uDiskInnerRs * uRs;
    float rOut = uDiskOuterRs * uRs;

    float dist = length(hitPos.xz);
    if (dist < rIn || dist > rOut)
        return vec4(0.0);

    float theta = atan(hitPos.z, hitPos.x);

    // 差速旋转会把噪声拧成细丝，改成"静态螺旋 + 全局自转 + 径向流入"
    float staticTwist = uTwist * pow(uRs / dist, 3.0);
    float spiralTheta = theta - staticTwist - uDiskTime;

    float basePeriod      = 10.0;
    float normalizedAngle = fract(spiralTheta / (2.0 * PI));
    float inflowSpeed     = 0.9;

    vec2  polarUV = vec2(dist * 5.0 + uDiskTime * inflowSpeed, normalizedAngle * basePeriod);
    float noise1  = fbmPeriodicY(polarUV, basePeriod);
    float gasDensity = noise1 + 0.1;

    // 径向归一化坐标：1 = 内缘，0 = 外缘
    float t = clamp(1.0 - (dist - rIn) / (rOut - rIn), 0.0, 1.0);

    // 三段颜色；每段内部再过一次 smoothstep，使 t=0.5 处导数为零（消折角）
    vec3 finalColor;
    if (t < 0.5)
    {
        float k = t * 2.0;
        k = k * k * (3.0 - 2.0 * k);
        finalColor = mix(COLOR_OUT, COLOR_MID, k);
    }
    else
    {
        float k = (t - 0.5) * 2.0;
        k = k * k * (3.0 - 2.0 * k);
        finalColor = mix(COLOR_MID, COLOR_IN, k);
    }

    float intensity = pow(t, 2.0) * uDiskIntensity * gasDensity;

    // 钟形遮罩：两条边都透明。不能写 smoothstep(1.0, 0.8, t)，那是规范里的未定义行为
    float alpha = smoothstep(0.0, 0.2, t) * (1.0 - smoothstep(0.8, 1.0, t));
    alpha *= gasDensity;

    return vec4(finalColor * intensity, clamp(alpha, 0.0, 1.0));
}

// outDisk：rgb 为已累积的盘色，a 为不透明度（前向合成），支持多次穿越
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
            step = min(h * (d / (5.0 * uRs)), 1.0 * uRs);   // 远场放大：接近段 65→32 步，逃逸段 125→45 步

        vec3 nextPos = pos + vel * step;

        // 与盘面 y = 0 求交：两端异号即穿过，线性插值定位交点
        float relYCur  = pos.y;
        float relYNext = nextPos.y;
        if (relYCur * relYNext <= 0.0)
        {
            float denom = abs(relYCur) + abs(relYNext);
            float tt = (denom > 1e-6) ? abs(relYCur) / denom : 0.5;   // 防 0/0
            vec3 hitPoint = mix(pos, nextPos, tt);

            vec4 diskHit = GetAccretionDiskColor(hitPoint);
            outDisk.rgb += (1.0 - outDisk.a) * diskHit.a * diskHit.rgb;
            outDisk.a   += (1.0 - outDisk.a) * diskHit.a;
        }

        vec3 a1 = Accel(pos);
        vec3 a2 = Accel(pos + vel * step * 0.5);
        vec3 a3 = Accel(pos + (vel + a1 * step * 0.5) * step * 0.5);
        vec3 a4 = Accel(pos + (vel + a2 * step) * step);

        vel = normalize(vel + (a1 + 2.0 * a2 + 2.0 * a3 + a4) * step / 6.0);
        pos = nextPos;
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

    // 被吞的像素背景取黑；但盘照旧叠加 —— 盘在视界前方，应当可见
    vec3 bg = (minDist < uRs) ? vec3(0.0)
                              : texture(envMap, dirToEquirect(bentDir)).rgb;

    vec3 color = bg * (1.0 - disk.a) + disk.rgb;

    FragColor = vec4(color, 1.0);
}