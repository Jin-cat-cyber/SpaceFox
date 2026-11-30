#version 330 core
in vec2 vUV;
out vec4 FragColor;

uniform sampler2D srcTexture;

void main()
{
    vec2 texel = 1.0 / vec2(textureSize(srcTexture, 0));

    // 3x3 tent£º[1 2 1] x [1 2 1] / 16
    vec3 c = texture(srcTexture, vUV).rgb * 4.0;
    c += (texture(srcTexture, vUV + texel * vec2( 1.0,  0.0)).rgb
        + texture(srcTexture, vUV + texel * vec2(-1.0,  0.0)).rgb
        + texture(srcTexture, vUV + texel * vec2( 0.0,  1.0)).rgb
        + texture(srcTexture, vUV + texel * vec2( 0.0, -1.0)).rgb) * 2.0;
    c +=  texture(srcTexture, vUV + texel * vec2( 1.0,  1.0)).rgb
       +  texture(srcTexture, vUV + texel * vec2(-1.0,  1.0)).rgb
       +  texture(srcTexture, vUV + texel * vec2( 1.0, -1.0)).rgb
       +  texture(srcTexture, vUV + texel * vec2(-1.0, -1.0)).rgb;

    FragColor = vec4(c / 16.0, 1.0);
}