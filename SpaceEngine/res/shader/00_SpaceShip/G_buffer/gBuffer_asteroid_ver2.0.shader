#version 330 core
layout (location = 0) in vec3 aPos;
layout (location = 1) in vec3 aNormal;
layout (location = 2) in vec2 aTexCoords;
layout (location = 3) in mat4 instanceMatrix;   // 实例化模型矩阵

out vec3 FragPos;
out vec2 TexCoords;
out vec3 WorldNormal;

uniform mat4 view;
uniform mat4 projection;

out float SubPixelCoverage;      // 亚像素覆盖率（1 = 正常，越小越淡）

// 亚像素实例淡出：0 = 关（默认，别的版本共用这两个着色器时不受影响）、1 = 开（28.0 打开）
uniform float uSubPixelFade;
uniform float uRockBoundR;       // 小行星网格的包围半径（世界单位，缩放 1.0 时）
uniform float uPixelScale;       // 0.5 * 视口高度 * projection[1][1]，即"单位距离上每世界单位的像素数"

void main()
{
    vec4 worldPos = instanceMatrix * vec4(aPos, 1.0);
    FragPos = worldPos.xyz;
    TexCoords = aTexCoords;
    mat3 normalMatrix = transpose(inverse(mat3(instanceMatrix)));
    WorldNormal = normalMatrix * aNormal;

    //  实例的世界半径 = 网格包围半径 × 实例缩放（取任一列长度，和剔除那边同一套算法）。
    //  投影像素半径 = 像素尺度 × 世界半径 / 视距；再按两个阈值折成覆盖率。
    //  uSubPixelFade = 0 时覆盖率恒为 1，本段完全无效。
    float instScale = max(length(instanceMatrix[0].xyz),
                      max(length(instanceMatrix[1].xyz), length(instanceMatrix[2].xyz)));
    float instDist  = max(-(view * vec4(instanceMatrix[3].xyz, 1.0)).z, 0.001);
    float instPixelR = uPixelScale * (uRockBoundR * instScale) / instDist;
    const float SUB_PIXEL_LO = 1.0;   // 像素半径低于它：完全淡出
    const float SUB_PIXEL_HI = 3.0;   // 高于它：原样
    SubPixelCoverage = mix(1.0, smoothstep(SUB_PIXEL_LO, SUB_PIXEL_HI, instPixelR), uSubPixelFade);


    gl_Position = projection * view * worldPos;
}