#version 330 core
in vec2 vUV;
out vec4 FragColor;

uniform sampler2D srcTexture;
uniform bool  uFirstPass;
uniform float uThreshold;   // 亮部阈值（HDR）
uniform float uKnee;        // 软膝半宽（HDR）：过渡带为 [thr - uKnee, thr + uKnee]

float Luma(vec3 c)
{
    return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

// 0) 清洗：NaN / Inf 一律挡在链外（NaN 沿 mip 链会被放大成整块黑矩形）
vec3 Sanitize(vec3 c)
{
    if (any(notEqual(c, c)))
        return vec3(0.0);
    return clamp(c, 0.0, 4000.0);
}

// 1) 软膝：在 [thr-k, thr+k] 之间用二次曲线过渡，抹掉阈值处的折点
//    contrib 保证连续：br = thr-k 时为 0，br = thr+k 时为 k/thr，中间由曲线接管
vec3 ThresholdSoft(vec3 c, float thr, float k)
{
    float br = max(max(c.r, c.g), c.b);
    float kw = max(k, 1e-4);

    float soft  = clamp(br - (thr - kw), 0.0, 2.0 * kw);
    float curve = soft * soft / (4.0 * kw + 1e-5);

    float contrib = max(curve, br - thr) / max(br, 1e-5);
    return c * contrib;
}

// 2) 逐采样累加：基础权重由滤波盒给定；首级再除以 (1 + 亮度) 做 Karis。
//    这里的 Karis 是"相对权重"，最后统一除以 wsum 归一化。
//    若不做归一化而直接乘 1/(1+亮度)，太阳这种大面积亮源会被整级压暗到近乎为零。
void AddTap(vec3 c, float baseWeight, inout vec3 acc, inout float wsum)
{
    float w = baseWeight;
    if (uFirstPass)
        w /= (1.0 + Luma(c));

    acc  += c * w;
    wsum += w;
}

void main()
{
    vec2 texel = 1.0 / vec2(textureSize(srcTexture, 0));

    vec3  acc  = vec3(0.0);
    float wsum = 0.0;

    // 2a) 2x2 box：四个半纹素采样，各 1/8，合计 1/2。
    //     这是 2x 下采样"目标纹素在源上真实覆盖的面积"，保证高频内容不被跳过。
    for (int y = 0; y < 2; y++)
    {
        for (int x = 0; x < 2; x++)
        {
            vec2 off = vec2(float(x), float(y)) - vec2(0.5);
            vec3 s = Sanitize(texture(srcTexture, vUV + texel * off).rgb);
            AddTap(s, 0.125, acc, wsum);
        }
    }

    // 2b) 3x3 二项式：九个整纹素采样，角 1/32、边 2/32、心 4/32，合计 1/2
    for (int y = -1; y <= 1; y++)
    {
        for (int x = -1; x <= 1; x++)
        {
            vec3 s = Sanitize(texture(srcTexture, vUV + texel * vec2(float(x), float(y))).rgb);
            float wgt = (x == 0 ? 2.0 : 1.0) * (y == 0 ? 2.0 : 1.0) / 32.0;
            AddTap(s, wgt, acc, wsum);
        }
    }

    vec3 sampled = acc / max(wsum, 1e-5);

    // 3) 只有首级筛亮部；后面各级都是纯滤波
    if (uFirstPass)
        sampled = ThresholdSoft(sampled, uThreshold, uKnee);

    FragColor = vec4(sampled, 1.0);
}