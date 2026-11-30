#version 330 core
in vec2 vUV;
out vec4 FragColor;

uniform sampler2D envMap;
uniform mat4  invViewProj;
uniform vec3  camPos;

// 透镜参数
uniform float uRs;        // 史瓦西半径（世界单位）
uniform float uGM;        // 引力参数；k = 2GM/uRs，推荐 GM = uRs（k = 2，见报告 §7）
uniform float uStep;      // 基础步长，以 uRs 为单位
uniform float uEscape;    // 逃逸半径（世界单位）
uniform int   uMaxSteps;  // 实际步数上限（配合下面的常量上界用）

#define MAX_STEPS 256

const float PI = 3.14159265359;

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

// 返回弯曲后的方向；minDist 输出整条路径到黑洞中心的最近距离
vec3 TraceRay(vec3 origin, vec3 dir, out float minDist)
{
    float h = uStep * uRs;

    vec3  pos = origin;
    vec3  vel = normalize(dir);
    minDist = 1e10;

    for (int i = 0; i < MAX_STEPS; i++)
    {
        if (i >= uMaxSteps)
            break;

        float d = length(pos);
        minDist = min(minDist, d);

        if (d > uEscape)
            break;

        // 自适应步长：近场缩短（照教程，下限 0.01 Rs）
        float step = h;
        if (d < 5.0 * uRs)
            step = max(h * (d / (5.0 * uRs)) * 0.25, 0.01 * uRs);

        // 位置先用当前速度推进（与教程一致：nextPos 在 RK4 之前算好）
        vec3 nextPos = pos + vel * step;

        // RK4：四次采样加速度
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
    // 屏幕 UV 反投影出世界空间射线
    vec4 clip  = vec4(vUV * 2.0 - 1.0, 1.0, 1.0);
    vec4 world = invViewProj * clip;
    vec3 dir   = normalize(world.xyz / world.w - camPos);

    float minDist = 0.0;
    vec3 bentDir = TraceRay(camPos, dir, minDist);

    // 视界：整条路径最近距离小于 Rs 即被吞，直接涂黑
    if (minDist < uRs)
    {
        FragColor = vec4(0.0, 0.0, 0.0, 1.0);
        return;
    }

    vec3 color = texture(envMap, dirToEquirect(bentDir)).rgb;
    FragColor = vec4(color, 1.0);
}