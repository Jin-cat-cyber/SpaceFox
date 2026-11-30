#pragma once
#include "Globals.h"
#include "Shader.h"

// 4 参数：老路径（内置"亮度提取 + 10 次模糊"），27.x ~ 29.0 用这一个，行为一字未改
void PostProcessing(Shader& brightPassShader, Shader& blurShader, Shader& compositeShader, 
    const unsigned int& quadVAO);

// 5 参数：bloomTexture 非 0 时直接用它（BloomMip 的第 0 级），跳过前两步；合成与深度 blit 不变
void PostProcessing(Shader& brightPassShader, Shader& blurShader, Shader& compositeShader,
    const unsigned int& quadVAO, unsigned int bloomTexture);
