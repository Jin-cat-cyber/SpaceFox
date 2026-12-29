#pragma once

// std::function：速度 prepass 的回调类型需要一个“可调用对象”容器。
#include <functional>
// std::unique_ptr、std::make_unique：TAA 独占持有 shader 资源。
#include <memory>

#include <glm/glm.hpp>

#include "Shader.h"

// TAA 时间抗锯齿的独立模块。
//
// 宿主负责：相机、场景、HDR FBO、每帧调用顺序。
// 模块负责：jitter、历史颜色、速度缓冲、上一帧深度、上一帧矩阵。
//
// 它不再依赖 Globals.h 的 gTaa，也不依赖旧 TAA.h 的 W_* 常量。
class TaaRenderer
{
public:
    // 帧开始需要宿主提供的量。
    struct FrameInput
    {
        // 本帧的 view 矩阵。
        glm::mat4 view{ 1.0f };
        // 未加 jitter 的 projection 矩阵；BeginFrame 会返回加过 jitter 的版本。
        glm::mat4 projection{ 1.0f };
        // 本帧相机位置；TAA 用它做去遮挡判断。
        glm::vec3 cameraPosition{ 0.0f };
        // 实际使用的 tan(fov / 2)。包含折跃 FOV 冲击后的值。
        float tanHalfFov = 0.0f;
        // 当前窗口宽高比。
        float aspect = 1.0f;
    };

    TaaRenderer() = default;
    ~TaaRenderer() = default;

    // 模块持有 GL 资源，不能被拷贝；否则两份对象会重复释放或状态分叉。
    TaaRenderer(const TaaRenderer&) = delete;
    TaaRenderer& operator=(const TaaRenderer&) = delete;

    // 在 OpenGL 上下文有效时调用；加载 shader，创建第一套历史资源。
    // shaderDir 是 TAA 着色器目录，例如 "res/shader/00_SpaceShip/TAA"。
    bool Init(const char* shaderDir, int width, int height);

    // 窗口尺寸变化时调用：重建本模块的 FBO，并让历史失效。
    void Resize(int width, int height);

    // 退出前调用：删除 FBO、纹理，以及 OpenGL shader program。
    // 必须在 glfwTerminate 之前调用；GL 上下文没了再调就晚了。
    void Shutdown();

    // 是否已经 Init 成功，且宽高有效。
    bool IsReady() const;

    // 帧开始：
    // 1. 按 frameIndex 选 jitter 样本；
    // 2. 把 jitter 加到 projection 的第三列；
    // 3. 保存当前帧的 view/projection/相机位置等；
    // 4. 返回加过 jitter 的 projection，宿主用它渲染整个场景。
    glm::mat4 BeginFrame(const FrameInput& frame);

    // 历史失效时调用：首帧、窗口重建、折跃传送等。
    void ResetHistory();

    // 速度绘制回调的类型：
    // 任意“接收 Shader& 并返回 void”的可调用对象都可以。
    // 这样模块不用 include Spaceship.h，也能让宿主在回调里画舰体。
    using VelocityDraw = std::function<void(Shader&)>;

    // 速度 prepass：
    // currentModel  = 本帧运动物体的模型矩阵；
    // previousModel = 该物体上一帧的模型矩阵，由宿主保存；
    // sceneDepth    = 本帧场景深度纹理，用来遮挡速度缓冲里被挡住的像素；
    // draw          = 宿主提供给模块的绘制回调。
    void RenderVelocity(const glm::mat4& currentModel,
        const glm::mat4& previousModel,
        unsigned int sceneDepth,
        const VelocityDraw& draw);

    // TAA 历史重建：
    // targetFBO    = 最后写回的目标 FBO；
    // sceneColor   = 本帧当前颜色；
    // sceneDepth   = 本帧当前深度；
    // quadVAO      = 全屏四边形，用于执行 TAA shader。
    void Resolve(unsigned int targetFBO,
        unsigned int sceneColor,
        unsigned int sceneDepth,
        unsigned int quadVAO);

    // 帧末：
    // 把本帧深度拷贝到 prevDepthFBO，作为下一帧的去遮挡依据；
    // 把 cur 状态复制成 prev 状态；frameIndex 加一；reset 清零。
    void EndFrame(unsigned int targetFBO);

    // 只读调试视图：返回的纹理仍由 TaaRenderer 持有，调用方不能删除或改写。
    unsigned int DebugVelocityTexture() const { return velocityTex; }
    unsigned int DebugHistoryTexture() const { return historyColor[historyRead]; }

private:
    // 只删除本模块的 FBO/纹理，不删 shader。
    // Resize 和 Shutdown 都复用它。
    void ReleaseTargets();

    // TAA resolve shader：taa_ver.shader + taa_frag6.0.shader。
    // 使用 unique_ptr，是因为 Init 之前它可以是 nullptr。
    std::unique_ptr<Shader> resolveShader;

    // 速度 prepass 的 shader：velocity_ver.shader + velocity_frag.shader。
    std::unique_ptr<Shader> velocityShader;

    // 历史颜色乒乓：historyRead 是本帧读的，historyWrite 是本帧写的。
    // 两个 FBO 不挂深度；历史颜色纹理是 RGBA16F。
    unsigned int historyFBO[2] = { 0, 0 };
    unsigned int historyColor[2] = { 0, 0 };

    // 速度缓冲：RGBA16F，NEAREST；本模块只读本像素的速度。
    // 它的深度附件在 RenderVelocity 里临时挂到本帧场景深度上。
    unsigned int velocityFBO = 0;
    unsigned int velocityTex = 0;

    // 上一帧场景深度：只挂深度附件，NEAREST。
    // 用来判断当前像素在上一帧是否被遮挡。
    unsigned int prevDepthFBO = 0;
    unsigned int prevDepthTex = 0;

    // 当前 TAA 历史资源对应的渲染分辨率。
    int width = 0;
    int height = 0;

    // 当前帧和上一帧的相机矩阵。
    // 不能每帧从 camera 重新算“上一帧”的矩阵，所以必须自己存。
    glm::mat4 curView{ 1.0f };
    glm::mat4 prevView{ 1.0f };
    glm::mat4 curProj{ 1.0f };
    glm::mat4 prevProj{ 1.0f };

    // 当前帧和上一帧的相机位置：去遮挡判断要比较世界空间距离。
    glm::vec3 curCamPos{ 0.0f };
    glm::vec3 prevCamPos{ 0.0f };

    // 当前帧、上一帧的亚像素抖动偏移（像素单位）。
    glm::vec2 curJitter{ 0.0f };
    glm::vec2 prevJitter{ 0.0f };

    // 当前帧实际使用的 FOV 和宽高比；天空支路重投影要用。
    float curTanHalfFov = 0.0f;
    float curAspect = 1.0f;

    //// 上一帧舰体的模型矩阵；速度 shader 用它计算世界空间运动矢量。
    //glm::mat4 prevShipModel{ 1.0f };
    // 【已废弃】单舰体版本：模块曾经自己保存上一帧舰体模型。
    // 现在上一帧舰体模型由宿主保存，并通过 RenderVelocity 的 previousModel 参数传入；
    // 模块只保留相机相关的上一帧矩阵。下面两行是旧写法留档，不要取消注释。

    // 抖动序列下标，按 JITTER_N 取模。
    int frameIndex = 0;

    // true 表示历史失效（首帧、Resize 后、折跃传送后）。
    bool reset = true;

    // 历史乒乓的下标：本帧读 historyRead，写 historyWrite。
    int historyRead = 0;
    int historyWrite = 1;
};