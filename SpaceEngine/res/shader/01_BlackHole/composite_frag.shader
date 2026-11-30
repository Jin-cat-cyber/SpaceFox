#version 330 core
in vec2 vUV;
out vec4 FragColor;

uniform sampler2D sceneTexture;
uniform sampler2D bloomTexture;
uniform float exposure;
uniform float bloomStrength;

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

    vec3 whiteScale = 1.0 / Uncharted2(vec3(11.2));
    c = Uncharted2(c) * whiteScale;

    FragColor = vec4(pow(clamp(c, 0.0, 1.0), vec3(1.0 / 2.2)), 1.0);
}