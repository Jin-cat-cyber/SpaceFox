// ============================================================
// BloomMip：多分辨率 Bloom（下采样链 + tent 上采样累加）
// 与 SMAA 的一处不同：GL 资源放在模块内部（文件级 static），
// 不进 Globals.h —— 这样旧版本完全不受影响，连"多看到几个未使用的全局量"都不会发生。
// 着色器不进模块：与 SMAA / SpaceShipWarp 一致，由调用方构造后传进来。
// ============================================================
#pragma once
#include "Shader.h"

namespace bloommip
{
    // 建链；窗口尺寸变化时再次调用即可（内部只重设纹理存储）
    void Init(int width, int height);

    void Release();

    // 亮部软膝阈值，默认 2.0（飞船场景里有太阳，比黑洞场景的 1.2 要高）
    void SetThreshold(float threshold);

    // 读 sceneTexture（场景 HDR），产出一整条 bloom 链。
    // 结束时把视口 / 混合 / 深度测试恢复原状（视口是按真值查出来再还原的）。
    void Pass(Shader& downShader, Shader& upShader, unsigned int sceneTexture, unsigned int quadVAO);

    // 第 0 级（半分辨率）的纹理 id，交给合成当 bloomTexture
    unsigned int Texture();
}
