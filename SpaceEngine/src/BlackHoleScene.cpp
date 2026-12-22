#include "BlackHoleScene.h"

#include <glm/gtc/matrix_transform.hpp>

#include <algorithm>
#include <cmath>
#include <iostream>
#include <vector>

#include "Globals.h"

namespace
{
    // 与 demo / 标定报告同一套模型（单位：Rs = 1、GM = Rs = 1）：
    //   a = -GM * x / |x|^3，速度每步重新归一化，RK4 四采样，自适应步长
    glm::vec3 AccelRs(const glm::vec3& p)
    {
        const float r2 = std::max(glm::dot(p, p), 1e-8f);
        return -p / (r2 * std::sqrt(r2));
    }

    // 积分一条射线，返回总偏折角（弧度）。b 是冲击参数（Rs 单位）
    float DeflectionAngle(float b, float startRs)
    {
        glm::vec3 p(-std::sqrt(std::max(startRs * startRs - b * b, 0.0f)), b, 0.0f);
        glm::vec3 v(1.0f, 0.0f, 0.0f);
        const glm::vec3 v0 = v;

        const int maxStepCount = 400000;
        for (int i = 0; i < maxStepCount; i++)
        {
            const float d = glm::length(p);
            if (i > 8 && d > startRs)
                break;

            float step;
            if (d < 5.0f)
                step = std::max(0.1f * d / 5.0f * 0.25f, 0.01f);
            else
                step = std::min(0.1f * d / 5.0f, 1.0f);

            const glm::vec3 a1 = AccelRs(p);
            const glm::vec3 a2 = AccelRs(p + v * step * 0.5f);
            const glm::vec3 a3 = AccelRs(p + (v + a1 * step * 0.5f) * step * 0.5f);
            const glm::vec3 a4 = AccelRs(p + (v + a2 * step) * step);

            v = glm::normalize(v + (a1 + 2.0f * a2 + 2.0f * a3 + a4) * step / 6.0f);
            p = p + v * step;
        }

        //// 起点球面之外的弱场尾项：alpha_tail = 2 Rs / startRs（Rs = 1）
        //return std::acos(std::clamp(glm::dot(v, v0), -1.0f, 1.0f)) + 2.0f / startRs;
                // 起点球面之外的弱场尾项：alpha_tail = b / R^2（Rs = 1）
        //  推导：∫_R^∞ (GM·b / r^2) dr = GM·b / (2R^2)，进出两条臂各一次，合起来是 b / R^2。
        //  之前写的 2/R 比真值大 4 倍，导致远场偏折过冲 39%（自检 2.78，应为 2.006）。
        return std::acos(std::clamp(glm::dot(v, v0), -1.0f, 1.0f)) + b / (startRs * startRs);
    }
}

void BlackHole::Init()
{
    const float logRange = std::log(tableMaxRatio);
    const float bMin = bcrit * tableMinRatio;          // 表的下界，避开 bcrit 处的发散
    const float bMax = bMin * tableMaxRatio;           // 表的上界

    std::vector<float> table(static_cast<size_t>(tableSize));
    for (int i = 0; i < tableSize; i++)
    {
        const float u = static_cast<float>(i) / static_cast<float>(tableSize - 1);
        //const float b = bcrit * std::exp(u * logRange);
        const float b = bMin * std::exp(u * logRange);
        table[static_cast<size_t>(i)] = DeflectionAngle(b, tableStartRs);
    }

    if (deflTex == 0)
        glGenTextures(1, &deflTex);

    glBindTexture(GL_TEXTURE_2D, deflTex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_R32F, tableSize, 1, 0, GL_RED, GL_FLOAT, table.data());
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

    // 弱场自检：b 最大处应有 alpha * b / Rs 趋于 2（k = 2）
    //const float bLast = bcrit * tableMaxRatio;
    //const float check = table.back() * bLast;          // Rs = 1
    //std::cout << "[BlackHole] 偏折表 " << tableSize << " 点，b in ["
    //    << bcrit << ", " << bLast << "] Rs；"
    //    << "alpha(b_max) = " << table.back()
    //    << "，弱场自检 alpha*b/Rs = " << check << "（应为 2）\n";
    
        // 弱场自检：b 最大处应有 alpha * b / Rs 趋于 2（k = 2）
    const float check = table.back() * bMax;           // Rs = 1
    std::cout << "[BlackHole] 偏折表 " << tableSize << " 点，b in ["
        << bMin << ", " << bMax << "] Rs；"
        << "alpha(b_min) = " << table.front() << "，alpha(b_max) = " << table.back()
        << "，弱场自检 alpha*b/Rs = " << check << "（应为 2）\n";

    std::cout << "[BlackHole] 位置 (" << position.x << ", " << position.y << ", " << position.z
        << ")，Rs = " << Rs << "，盘 " << diskInner << " ~ " << diskOuter << " Rs\n";
}

void BlackHole::Release()
{
    if (deflTex != 0)
    {
        glDeleteTextures(1, &deflTex);
        deflTex = 0;
    }
}

//void BlackHole::Update(float dt)
//{
//    diskTime += dt;
//}

void BlackHole::Update(float dt)
{
    diskTime += dt; // *0.1f;
}

void BlackHole::Render(Shader& lensShader, Camera_ver2& camera, const glm::mat4& projection,
    unsigned int quadVAO)
{
    /*const glm::mat4 view = glm::lookAt(camera.Position, camera.Position + camera.Front, camera.Up);
    const glm::mat4 invVP = glm::inverse(projection * view);*/

    // 与场景完全相同的视图矩阵：天空盒、几何、本 pass 必须从同一个相机出发
    const glm::mat4 view = camera.GetViewMatrix();
    const glm::mat4 invVP = glm::inverse(projection * view);

    lensShader.use();
    lensShader.setMat4("invViewProj", invVP);
    lensShader.setVec3("camPos", camera.Position);
    lensShader.setVec3("uHolePos", position);
    lensShader.setFloat("uWorldRs", Rs);
    lensShader.setVec2("uScreenSize", static_cast<float>(windowwidth), static_cast<float>(windowheight));

    // 偏折表
    const float tableMinRs = bcrit * tableMinRatio;
    lensShader.setFloat("uBcrit", bcrit);
    lensShader.setFloat("uLogRange", std::log(tableMaxRatio));
    lensShader.setFloat("uTableMinRs", tableMinRs);
    lensShader.setFloat("uTableMaxRs", tableMinRs * tableMaxRatio);
    lensShader.setFloat("uAlphaMax", alphaMax);
    lensShader.setFloat("uMarchRs", marchRs);
    lensShader.setFloat("uBlend0", blendRs0);
    lensShader.setFloat("uBlend1", blendRs1);

    // 近场步进（内部量纲：Rs = 1、GM = 1）
    lensShader.setFloat("uRs", 1.0f);
    lensShader.setFloat("uGM", 1.0f);
    lensShader.setFloat("uStep", stepRs);
    lensShader.setFloat("uEscape", escapeRs);
    lensShader.setInt("uMaxSteps", maxSteps);

    // 盘
    lensShader.setFloat("uDiskInnerRs", diskInner);
    lensShader.setFloat("uDiskOuterRs", diskOuter);
    lensShader.setFloat("uDiskTime", diskTime);
    lensShader.setFloat("uDiskIntensity", diskIntensity);
    lensShader.setFloat("uDiskThickness", diskThickness);
    lensShader.setFloat("uSigma", sigma);
    lensShader.setFloat("uDustLo", dustLo);
    lensShader.setFloat("uDustHi", dustHi);
    lensShader.setFloat("uDustPower", dustPower);
    lensShader.setFloat("uTwist", twist);

    lensShader.setInt("envCube", 0);
    lensShader.setInt("uDeflTex", 1);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_CUBE_MAP, envCubemap);
    glActiveTexture(GL_TEXTURE1);
    glBindTexture(GL_TEXTURE_2D, deflTex);
    glActiveTexture(GL_TEXTURE0);

    //GLboolean depthMask;
    //glGetBooleanv(GL_DEPTH_WRITEMASK, &depthMask);

    //// 与天空盒同一套深度语义：z 在远平面（顶点着色器给 NDC z = 1），
    //// 用 LEQUAL 才允许"1.0 <= 1.0"通过 —— 于是只覆盖深度仍为 1 的背景像素，
    //// 小行星带、行星等几何照常挡在黑洞前面。
    //glDepthFunc(GL_LEQUAL);
    //glDepthMask(GL_FALSE);          // 不写深度：不改变背景像素的深度，后面的太阳/行星照常绘制

    //glBindVertexArray(quadVAO);
    //glDrawArrays(GL_TRIANGLES, 0, 6);

    //glDepthFunc(GL_LESS);           // 恢复工程默认（Skybox::SkyboxRender 也是这么收尾的）
    //glDepthMask(depthMask);


        // 视口必须显式设置并还原（BH-05）：全屏 pass 一旦依赖隐式状态，
    //  前一个 pass 留下的非全屏视口就会把输出裁成一个矩形 ——
    //  症状是竖直硬边 + 条纹，而且只随镜头移动断续出现。
    GLint viewport[4];
    glGetIntegerv(GL_VIEWPORT, viewport);
    glViewport(0, 0, windowwidth, windowheight);

    GLboolean depthMask;
    glGetBooleanv(GL_DEPTH_WRITEMASK, &depthMask);

    // 与天空盒同一套深度语义（BH-04）：顶点着色器给 NDC z = 0.999999，比远平面让进 1e-6。
    //  【BH-06】不能让 z 正好压在远平面上（z = 1.0）：那样与深度 1.0 是"等值比较"，
    //  实测在部分像素上会落到失败侧，整个 pass 被切成两半、缺的那半显示未做透镜的原始天空。
    //  让进 1e-6 后比较变成严格小于，稳定通过，且仍只覆盖"深度 == 1"的背景像素；
    //  小行星带、行星等几何照常挡在黑洞前面。
    glDepthFunc(GL_LEQUAL);
    glDepthMask(GL_FALSE);          // 不写深度：不改变背景像素的深度，后面的太阳/行星照常绘制

    glBindVertexArray(quadVAO);
    glDrawArrays(GL_TRIANGLES, 0, 6);

    glDepthFunc(GL_LESS);           // 恢复工程默认（Skybox::SkyboxRender 也是这么收尾的）
    glDepthMask(depthMask);
    glViewport(viewport[0], viewport[1], viewport[2], viewport[3]);

    //// 【临时诊断 T5】完全关掉深度测试，判断"半边不画"是深度拒绝还是几何没覆盖
    //glDisable(GL_DEPTH_TEST);

    //glBindVertexArray(quadVAO);
    //glDrawArrays(GL_TRIANGLES, 0, 6);

    //glEnable(GL_DEPTH_TEST);
    //glDepthFunc(GL_LESS);
    //glDepthMask(depthMask);
    //glViewport(viewport[0], viewport[1], viewport[2], viewport[3]);
}