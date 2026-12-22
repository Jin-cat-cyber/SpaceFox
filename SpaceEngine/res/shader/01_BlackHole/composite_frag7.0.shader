#version 330 core
in vec2 vUV;
out vec4 FragColor;

uniform sampler2D sceneTexture;
uniform sampler2D bloomTexture;
uniform float exposure;
uniform float bloomStrength;

// 0 = 原来的 Uncharted2；1 = 原文 Image 的调色链
#define ARTICLE_GRADE 1

// 与工程里 composite_frag2.0 同一条曲线，保证观感衔接
vec3 Uncharted2(vec3 x)
{
    const float A = 0.15, B = 0.50, C = 0.10, D = 0.20, E = 0.02, F = 0.30;
    return ((x * (A * x + C * B) + D * E) / (x * (A * x + B) + D * F)) - E / F;
}

void main()
{
    vec3 c = texture(sceneTexture, vUV).rgb
           + texture(bloomTexture, vUV).rgb * bloomStrength;

    c *= exposure;

#if ARTICLE_GRADE
    // 照抄原文 Image 103-125 行。差异只有一处：bloom 用我们自己的 BloomMip，
    //   不搬它的 8 级 mip 树，也不搬 BufferA 里那句逆 tonemap。
    c = pow(max(c, vec3(0.0)), vec3(1.5));
    c = c / (1.0 + c);                              // Reinhard
    c = pow(max(c, vec3(0.0)), vec3(1.0 / 1.5));
    c = c * c * (3.0 - 2.0 * c);                    // 原文 mix(color, color^2(3-2color), 1.0)
    c = pow(max(c, vec3(0.0)), vec3(1.3, 1.20, 1.0));   // 分级 gamma：R 压得最多，整体偏冷
    c = clamp(c * 1.01, 0.0, 1.0);
    c = pow(max(c, vec3(0.0)), vec3(0.7 / 2.2));    // gamma 3.14：大幅提亮暗部
#else
    vec3 whiteScale = 1.0 / Uncharted2(vec3(11.2));
    c = Uncharted2(c) * whiteScale;
    c = pow(clamp(c, 0.0, 1.0), vec3(1.0 / 2.2));
#endif

    FragColor = vec4(c, 1.0);
}