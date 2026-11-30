#version 330 core
in vec2 vUV;
out vec4 FragColor;

uniform sampler2D srcTexture;

void main()
{
    vec2 texel = 1.0 / vec2(textureSize(srcTexture, 0));

    // 3x3 tent：[1 2 1] x [1 2 1] / 16
    vec3 c = texture(srcTexture, vUV).rgb * 4.0;
    c += (texture(srcTexture, vUV + texel * vec2( 1.0,  0.0)).rgb
        + texture(srcTexture, vUV + texel * vec2(-1.0,  0.0)).rgb
        + texture(srcTexture, vUV + texel * vec2( 0.0,  1.0)).rgb
        + texture(srcTexture, vUV + texel * vec2( 0.0, -1.0)).rgb) * 2.0;
    c +=  texture(srcTexture, vUV + texel * vec2( 1.0,  1.0)).rgb
       +  texture(srcTexture, vUV + texel * vec2(-1.0,  1.0)).rgb
       +  texture(srcTexture, vUV + texel * vec2( 1.0, -1.0)).rgb
       +  texture(srcTexture, vUV + texel * vec2(-1.0, -1.0)).rgb;

    //FragColor = vec4(c / 16.0, 1.0);

    vec3 o = c / 16.0;
    if (any(notEqual(o, o)))        // 上一级若残留 NaN，这里挡住，别让它继续往上放大
        o = vec3(0.0);
    FragColor = vec4(clamp(o, 0.0, 4000.0), 1.0);
}