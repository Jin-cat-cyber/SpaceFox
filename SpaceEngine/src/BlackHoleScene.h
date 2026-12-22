#pragma once
#include <glad/glad.h>
#include <glm/glm.hpp>

#include "Shader.h"
#include "Camera_ver2.h"

// 场景里的黑洞：全屏背景 pass（天空盒之后、太阳之前），不写深度。
// 形态：类只装数据 + Update/Render 分离 + GL 资源尽量外置；
//       唯一自持的资源是偏折表纹理（它是"这个黑洞"的数据，不是场景公共资源）。
class BlackHole
{
public:
    // ---- 摆位 ----
    glm::vec3 position = glm::vec3(900.0f, 100.0f, -1000.0f);
    float     Rs = 45.0f;         // 史瓦西半径（世界单位）
    float     diskTime = 0.0f;

    // ---- 偏折表 ----
    float bcrit = 2.688f;       // 临界冲击参数（Rs 倍数，k = 2 的实测值）
    int   tableSize = 256;          // 采样数（按 log 等距）
    float tableMaxRatio = 22.0f;        // 表的 b 上界 = bcrit * 22，更远处用弱场解析
    float tableMinRatio = 1.05f;        // 表的下界 = bcrit * 1.05（b 趋近 bcrit 时偏折发散，避开它）
    float alphaMax = 1.5f;         // 偏折上限（弧度）：防止 1 - alpha*perp 折叠成闪动的亮环
    float tableStartRs = 120.0f;       // 积分起点半径（Rs），外部尾项按 2/startRs 补

    // ---- 近场数值步进（盘与次级像）----
    float marchRs = 7.0f;             // b 小于此值才做数值步进
    float blendRs0 = 5.5f;             // 与表值交接的过渡带下界
    float blendRs1 = 7.0f;             // 过渡带上界（等于 marchRs）
    float stepRs = 0.2f;
    float escapeRs = 30.0f;
    int   maxSteps = 1024;

    // ---- 盘与观感（Rs 倍数，与着色器量纲一致）----
    float diskInner = 2.7f;
    float diskOuter = 5.5f; // 6.0
    float diskIntensity = 6.0f;
    float diskThickness = 0.25f;
    float sigma = 10.0f;
    float dustLo = 0.32f;
    float dustHi = 0.58f;
    float dustPower = 2.0f;
    float twist = 3.0f;

    void Init();        // 建表 + 上传 1D 纹理 + 打印弱场自检
    void Release();     // 删表纹理（退出时调用即可）
    void Update(float dt);

    void Render(Shader& lensShader, Camera_ver2& camera, const glm::mat4& projection,
        unsigned int quadVAO);

private:
    unsigned int deflTex = 0;           // N x 1 的 R32F 纹理
};

