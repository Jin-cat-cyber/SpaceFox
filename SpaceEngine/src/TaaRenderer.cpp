#include "TaaRenderer.h"

#include <glad/glad.h>

#include <iostream>
#include <string>

// 下面这些只在本 .cpp 内可见：
// - JITTER_N / JITTER_PX：抖动序列长度和幅度；
// - ShaderPath / RadicalInverse / FrameJitter：内部辅助函数；
// - GlStateGuard：RAII 形式保存/恢复 GL 状态。
namespace
{
    constexpr int JITTER_N = 8;
    constexpr float JITTER_PX = 0.40f;

    // 拼接 shader 文件完整路径。
    std::string ShaderPath(const char* dir, const char* file)
    {
        return std::string(dir) + "/" + file;
    }

    // 基数 b 的 radical inverse：把 n 的 b 进制数字倒过来，
    // 得到 0 到 1 之间的低差异序列样本。
    float RadicalInverse(int n, int base)
    {
        float f = 1.0f;
        float r = 0.0f;
        while (n > 0)
        {
            f /= static_cast<float>(base);
            r += f * static_cast<float>(n % base);
            n /= base;
        }
        return r;
    }

    // 第 index 帧的亚像素抖动，幅度约 ±JITTER_PX 像素。
    // index 从 0 开始，内部转成从 1 开始以对应原来的样本序列。
    glm::vec2 FrameJitter(int index)
    {
        const int n = index + 1;
        return glm::vec2(
            (RadicalInverse(n, 2) - 0.5f) * (2.0f * JITTER_PX),
            (RadicalInverse(n, 3) - 0.5f) * (2.0f * JITTER_PX));
    }

    // 这个守卫负责在模块调用前后保留宿主的 GL 状态。
    // 构造函数保存，析构函数恢复；离开作用域自动执行。
    class GlStateGuard
    {
    public:
        GlStateGuard()
        {
            // glIsEnabled 查询开关状态；glGet* 查询数值状态。
            depthTest = glIsEnabled(GL_DEPTH_TEST);
            blend = glIsEnabled(GL_BLEND);
            glGetBooleanv(GL_DEPTH_WRITEMASK, &depthMask);
            glGetIntegerv(GL_DEPTH_FUNC, &depthFunc);
            glGetIntegerv(GL_FRAMEBUFFER_BINDING, &fbo);
            glGetIntegerv(GL_VIEWPORT, viewport);
            glGetIntegerv(GL_ACTIVE_TEXTURE, &activeTexture);
            glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &vao);
        }

        ~GlStateGuard()
        {
            glBindFramebuffer(GL_FRAMEBUFFER, fbo);
            glViewport(viewport[0], viewport[1], viewport[2], viewport[3]);
            if (depthTest) glEnable(GL_DEPTH_TEST);
            else glDisable(GL_DEPTH_TEST);
            glDepthFunc(depthFunc);
            glDepthMask(depthMask);
            if (blend) glEnable(GL_BLEND);
            else glDisable(GL_BLEND);
            glActiveTexture(activeTexture);
            glBindVertexArray(vao);
        }

    private:
        GLboolean depthTest = GL_FALSE;   // 之前是否开启深度测试
        GLboolean blend = GL_FALSE;       // 之前是否开启混合
        GLboolean depthMask = GL_TRUE;    // 之前是否写深度
        GLint depthFunc = GL_LESS;        // 之前的深度比较函数
        GLint fbo = 0;                    // 之前绑定的 FBO
        GLint viewport[4] = { 0, 0, 0, 0 }; // 之前的视口
        GLint activeTexture = GL_TEXTURE0;  // 之前激活的纹理单元
        GLint vao = 0;                    // 之前绑定的 VAO
    };
}

// Init：加载两个 shader，然后创建历史资源。
// 如果之前已经 Init 过，Shutdown 先清掉旧资源，避免重复初始化泄漏。
bool TaaRenderer::Init(const char* shaderDir, int newWidth, int newHeight)
{
    Shutdown();

    // Shader 构造函数要接收 const char*。
    // ShaderPath 返回临时 std::string，.c_str() 在构造函数调用期间有效。
    resolveShader = std::make_unique<Shader>(
        ShaderPath(shaderDir, "taa_ver.shader").c_str(),
        ShaderPath(shaderDir, "taa_frag6.0.shader").c_str());

    velocityShader = std::make_unique<Shader>(
        ShaderPath(shaderDir, "velocity_ver.shader").c_str(),
        ShaderPath(shaderDir, "velocity_frag.shader").c_str());

    Resize(newWidth, newHeight);
    return IsReady();
}

// Resize：重建本模块的 FBO。
// 窗口变化后历史内容尺寸已经不对，所以重建完要 reset=true。
void TaaRenderer::Resize(int newWidth, int newHeight)
{
    if (!resolveShader || !velocityShader)
        return;
    if (newWidth <= 0 || newHeight <= 0)
        return;

    // 重建期间会绑定各种 FBO，结束后恢复调用前绑定的那个。
    GLint previousFBO = 0;
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &previousFBO);

    ReleaseTargets();

    width = newWidth;
    height = newHeight;

    // 历史颜色 FBO 两张：RGBA16F、LINEAR、CLAMP_TO_EDGE。
    // 线性过滤是必须的：重投影后的历史 UV 是小数坐标。
    glGenFramebuffers(2, historyFBO);
    glGenTextures(2, historyColor);
    for (int i = 0; i < 2; ++i)
    {
        glBindFramebuffer(GL_FRAMEBUFFER, historyFBO[i]);
        glBindTexture(GL_TEXTURE_2D, historyColor[i]);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, width, height, 0, GL_RGBA, GL_FLOAT, NULL);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, historyColor[i], 0);
        if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
            std::cout << "TAA History FBO incomplete! " << i << std::endl;
    }

    // 速度缓冲：RGBA16F、NEAREST。
    // 深度附件不在这里挂，因为场景深度纹理每帧由 RenderVelocity 传进来。
    glGenFramebuffers(1, &velocityFBO);
    glBindFramebuffer(GL_FRAMEBUFFER, velocityFBO);
    glGenTextures(1, &velocityTex);
    glBindTexture(GL_TEXTURE_2D, velocityTex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, width, height, 0, GL_RGBA, GL_FLOAT, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, velocityTex, 0);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
        std::cout << "Velocity FBO incomplete!" << std::endl;

    // 上一帧深度：只挂深度附件，NEAREST。
    glGenFramebuffers(1, &prevDepthFBO);
    glBindFramebuffer(GL_FRAMEBUFFER, prevDepthFBO);
    glGenTextures(1, &prevDepthTex);
    glBindTexture(GL_TEXTURE_2D, prevDepthTex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_DEPTH_COMPONENT24, width, height, 0, GL_DEPTH_COMPONENT, GL_FLOAT, NULL);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_COMPARE_MODE, GL_NONE);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, prevDepthTex, 0);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
        std::cout << "TAA PrevDepth FBO incomplete!" << std::endl;

    glBindFramebuffer(GL_FRAMEBUFFER, previousFBO);

    historyRead = 0;
    historyWrite = 1;
    reset = true;
}

// 只删本模块的 FBO 和纹理；shader 由 Shutdown 处理。
void TaaRenderer::ReleaseTargets()
{
    for (int i = 0; i < 2; ++i)
    {
        if (historyFBO[i])
        {
            glDeleteFramebuffers(1, &historyFBO[i]);
            historyFBO[i] = 0;
        }
        if (historyColor[i])
        {
            glDeleteTextures(1, &historyColor[i]);
            historyColor[i] = 0;
        }
    }

    if (velocityFBO)
    {
        glDeleteFramebuffers(1, &velocityFBO);
        velocityFBO = 0;
    }
    if (velocityTex)
    {
        glDeleteTextures(1, &velocityTex);
        velocityTex = 0;
    }
    if (prevDepthFBO)
    {
        glDeleteFramebuffers(1, &prevDepthFBO);
        prevDepthFBO = 0;
    }
    if (prevDepthTex)
    {
        glDeleteTextures(1, &prevDepthTex);
        prevDepthTex = 0;
    }
}

// Shutdown：先删 FBO/纹理，再删 shader program。
// 注意：unique_ptr 的析构不会删除 OpenGL program，必须手动 glDeleteProgram。
void TaaRenderer::Shutdown()
{
    ReleaseTargets();

    if (resolveShader)
    {
        glDeleteProgram(resolveShader->ID);
        resolveShader.reset();
    }
    if (velocityShader)
    {
        glDeleteProgram(velocityShader->ID);
        velocityShader.reset();
    }

    width = 0;
    height = 0;
    reset = true;
    frameIndex = 0;
}

bool TaaRenderer::IsReady() const
{
    return resolveShader && velocityShader && width > 0 && height > 0;
}

// 帧开始：加 jitter，保存当前帧状态。
glm::mat4 TaaRenderer::BeginFrame(const FrameInput& frame)
{
    if (!IsReady())
        return frame.projection;

    // jitter 只取当前 frameIndex 对应的样本。
    const glm::vec2 jitter = FrameJitter(frameIndex % JITTER_N);

    // 抖动加在投影矩阵的第三列：它乘的是 z_e，
    // 经过透视除法后才是在屏幕上恒定像素的偏移。
    glm::mat4 projection = frame.projection;
    projection[2][0] += -2.0f * jitter.x / static_cast<float>(width);
    projection[2][1] += -2.0f * jitter.y / static_cast<float>(height);

    curView = frame.view;
    curProj = projection;
    curCamPos = frame.cameraPosition;
    curTanHalfFov = frame.tanHalfFov;
    curAspect = frame.aspect;
    curJitter = jitter;

    return projection;
}

void TaaRenderer::ResetHistory()
{
    reset = true;
}

// 速度 prepass：画舰体到速度缓冲。
void TaaRenderer::RenderVelocity(const glm::mat4& currentModel,
    const glm::mat4& previousModel,
    unsigned int sceneDepth,
    const VelocityDraw& draw)
{
    if (!IsReady() || !draw)
        return;

    // 保存宿主状态；函数退出时自动恢复。
    GlStateGuard guard;

    glBindFramebuffer(GL_FRAMEBUFFER, velocityFBO);

    // 临时把场景深度挂到速度 FBO 上，让深度测试知道哪些舰体像素被遮挡。
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_TEXTURE_2D, sceneDepth, 0);

    // 速度缓冲必须是全 0 开头；a=1 才表示“这一像素有有效的速度”。
    // 这里不用 glClear，因为它会受全局 glClearColor 的 alpha 影响。
    const float clearValue[4] = { 0.0f, 0.0f, 0.0f, 0.0f };
    glClearBufferfv(GL_COLOR, 0, clearValue);

    glViewport(0, 0, width, height);
    glEnable(GL_DEPTH_TEST);
    glDepthFunc(GL_LEQUAL);
    glDepthMask(GL_FALSE);
    glDisable(GL_BLEND);

    velocityShader->use();
    velocityShader->setMat4("uVPCur", curProj * curView);
    velocityShader->setMat4("uModelCur", currentModel);
    velocityShader->setMat4("uModelPrev", previousModel);
    velocityShader->setMat4("uVPPrev", prevProj * prevView);
    velocityShader->setVec2("uScreenSize", static_cast<float>(width), static_cast<float>(height));

    // 执行宿主提供的绘制回调，把舰体画进速度缓冲。
    draw(*velocityShader);

    //// 本帧模型矩阵留到下一帧，作为“上一帧模型”。
    //prevShipModel = model;
    // 【已废弃】单舰体版本：这里曾在速度 prepass 末尾自己更新上一帧舰体模型。
    // 现在由宿主在帧末更新 taaPrevShipModel，并在下一帧作为 previousModel 传入；
    // 下面一行是旧写法留档，不要取消注释。
}

// 历史重建：读取当前颜色/深度/历史/速度/上一帧深度，写历史并复制回目标。
void TaaRenderer::Resolve(unsigned int targetFBO,
    unsigned int sceneColor,
    unsigned int sceneDepth,
    unsigned int quadVAO)
{
    if (!IsReady())
        return;

    GlStateGuard guard;

    // rCur / rPrev 是“视角到世界”的旋转。
    const glm::mat3 rCur = glm::transpose(glm::mat3(curView));
    const glm::mat3 rPrev = glm::transpose(glm::mat3(prevView));

    resolveShader->use();

    // 绑定 TAA 需要读取的五张纹理。
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, sceneColor);
    resolveShader->setInt("uScene", 0);

    glActiveTexture(GL_TEXTURE1);
    glBindTexture(GL_TEXTURE_2D, sceneDepth);
    resolveShader->setInt("uDepth", 1);

    glActiveTexture(GL_TEXTURE2);
    glBindTexture(GL_TEXTURE_2D, historyColor[historyRead]);
    resolveShader->setInt("uHistory", 2);

    glActiveTexture(GL_TEXTURE3);
    glBindTexture(GL_TEXTURE_2D, prevDepthTex);
    resolveShader->setInt("uPrevDepth", 3);

    glActiveTexture(GL_TEXTURE4);
    glBindTexture(GL_TEXTURE_2D, velocityTex);
    resolveShader->setInt("uVelocity", 4);

    // 矩阵、FOV、屏幕尺寸、抖动、相机位置。
    resolveShader->setMat4("uInvVP", glm::inverse(curProj * curView));
    resolveShader->setMat4("uVPPrev", prevProj * prevView);
    resolveShader->setMat4("uProjPrev", prevProj);
    resolveShader->setMat4("uInvVPPrev", glm::inverse(prevProj * prevView));
    resolveShader->setMat3("uOrientCur", rCur);
    // uSkyRot 要“世界方向到上一帧视角”，所以是 transpose(rPrev)。
    resolveShader->setMat3("uSkyRot", glm::transpose(rPrev));
    resolveShader->setFloat("uTanHalfFov", curTanHalfFov);
    resolveShader->setFloat("uAspect", curAspect);
    resolveShader->setVec2("uScreenSize", static_cast<float>(width), static_cast<float>(height));
    resolveShader->setVec2("uJitterPx", curJitter);
    resolveShader->setVec2("uJitterPrevPx", prevJitter);
    resolveShader->setInt("uHasHistory", reset ? 0 : 1);
    resolveShader->setVec3("uCamPos", curCamPos);
    resolveShader->setVec3("uCamPosPrev", prevCamPos);
    // 5.0 不再保留 M1/M2/M3，调试模式固定为 0。
    resolveShader->setInt("uDebugMode", 0);

    glBindFramebuffer(GL_FRAMEBUFFER, historyFBO[historyWrite]);
    glViewport(0, 0, width, height);
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_BLEND);
    glBindVertexArray(quadVAO);
    glDrawArrays(GL_TRIANGLES, 0, 6);
    glBindVertexArray(0);

    // 把本帧刚写入的历史拷贝回目标 FBO。
    // targetFBO 通常是 hdrFBO，后面 bloom/post 都从它继续。
    glBindFramebuffer(GL_READ_FRAMEBUFFER, historyFBO[historyWrite]);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, targetFBO);
    glBlitFramebuffer(0, 0, width, height, 0, 0, width, height,
        GL_COLOR_BUFFER_BIT, GL_NEAREST);

    // 乒乓交换：本帧写的变成下一帧读的。
    const int swap = historyRead;
    historyRead = historyWrite;
    historyWrite = swap;
}

// 帧末：上一帧深度归档，状态推进。
void TaaRenderer::EndFrame(unsigned int targetFBO)
{
    if (!IsReady())
        return;

    GlStateGuard guard;

    // targetFBO 是本帧最终场景的深度来源；复制到 prevDepthFBO。
    glBindFramebuffer(GL_READ_FRAMEBUFFER, targetFBO);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, prevDepthFBO);
    glBlitFramebuffer(0, 0, width, height, 0, 0, width, height,
        GL_DEPTH_BUFFER_BIT, GL_NEAREST);

    // 当前状态变成下一帧的“上一帧”。
    prevView = curView;
    prevProj = curProj;
    prevJitter = curJitter;
    prevCamPos = curCamPos;
    frameIndex++;
    reset = false;
}