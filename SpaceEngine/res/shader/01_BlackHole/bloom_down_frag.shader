#version 330 core
in vec2 vUV;
out vec4 FragColor;

uniform sampler2D srcTexture;
uniform bool  uFirstPass;
uniform float uThreshold;

float Luma(vec3 c)
{
    return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

// 软膝阈值：保色相，只砍掉低于阈值的部分
vec3 ThresholdSoft(vec3 c, float thr)
{
    float l = Luma(c);
    float k = max(l - thr, 0.0) / max(l, 1e-4);
    return c * k;
}

// 把 NaN / Inf 清成有限值再参与滤波。
// 必须清的理由：旧路径靠"比较 + 丢弃"筛亮部，NaN 比较恒为 false 因此被静默滤掉；
// 这里做的是软膝除法，Inf/Inf 得到 NaN，而 NaN 一旦进链会被 tent 逐级放大成整块黑色矩形。
vec3 Sanitize(vec3 c)
{
    if (any(notEqual(c, c)))        // 含 NaN 分量（NaN 与自身比较恒不相等）
        return vec3(0.0);
    return clamp(c, 0.0, 4000.0);   // 同时压平 ±Inf 与过大的辐射亮度
}

void main()
{
    vec2 texel = 1.0 / vec2(textureSize(srcTexture, 0));

    vec3  acc  = vec3(0.0);
    float wsum = 0.0;

    for (int y = -1; y <= 1; y++)
    {
        for (int x = -1; x <= 1; x++)
        {
            //vec3 s = texture(srcTexture, vUV + texel * vec2(float(x), float(y))).rgb;
            vec3 s = Sanitize(texture(srcTexture, vUV + texel * vec2(float(x), float(y))).rgb);
            float w = (x == 0 ? 2.0 : 1.0) * (y == 0 ? 2.0 : 1.0);

            if (uFirstPass)
            {
                s = ThresholdSoft(s, uThreshold);
                w *= 1.0 / (1.0 + Luma(s));      // Karis 平均，压单像素鬼火
            }

            acc  += s * w;
            wsum += w;
        }
    }

    FragColor = vec4(acc / max(wsum, 1e-4), 1.0);
}