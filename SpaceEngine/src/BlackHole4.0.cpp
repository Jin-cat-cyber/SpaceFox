// ============================================================================
// 黑洞演示（独立 demo，不属于 SpaceShip 系列）
// 整份受门控 SHIP_BLACKHOLE 保护：默认休眠、不参与编译。
// 它与 SpaceShip29.0 各有一个 main，二者不能同时活跃（否则 LNK2005）。
//
// 输入与相机全部复用飞船那一套（Globals.h 里的 camera / lastX / lastY /
// firstMouse / deltaTime / cursorLocked / tabKeyPressed / currentMode），
// 以便将来整合时只需替换 main 里的渲染部分。
//
// 分块进度：
//   B1-a  骨架：窗口 / HDR 目标 / 全屏四边形 / 轨道相机 / 环境采样 / tonemap
//   B1-b  光线弯曲（RK4 + 视界涂黑）
//   B1-c  平面吸积盘（噪声 + 颜色 + alpha 累积）
//   B1-d  mip 链 bloom
// ============================================================================

#include <glad/glad.h>
#include <glfw3.h>
#include <glm/glm.hpp>
#include <glm/gtc/matrix_transform.hpp>
#include <stb_image.h>
#include <iostream>
#include <cmath>
#include "Globals.h"
#include "Shader.h"

#ifdef SHIP_BLACKHOLE_4_0

void framebuffer_size_callback(GLFWwindow* window, int width, int height);
void processInput(GLFWwindow* window);
void mouse_callback(GLFWwindow* window, double xpos, double ypos);
void scroll_callback(GLFWwindow* window, double xoffset, double yoffset);
void window_focus_callback(GLFWwindow* window, int focused);  // 窗口焦点回调（抢回焦点时重置鼠标首帧标志）


// ---- mip 链 bloom（第一级取半分辨率，共 6 级）----
#define BLOOM_LEVELS 6

static unsigned int bhBloomFBO[BLOOM_LEVELS];
static unsigned int bhBloomTex[BLOOM_LEVELS];
static int          bhBloomW[BLOOM_LEVELS];
static int          bhBloomH[BLOOM_LEVELS];

void ReBuildBloomChain(int width, int height);

// ---- 轨道相机参数 ----
// 水平角与俯仰角直接复用 Globals.h 的 orbitYaw / orbitPitch（Sm:182-183），
// 单位是【度】，与飞船模式-3 环视一致（那边同样写成 glm::radians(orbitYaw)）；
// 这里只补一个半径与三个本单位常量。
static float orbitDist = 18.0f;                      // 到黑洞的距离

static const float ORBIT_DIST_MIN = 4.0f;
static const float ORBIT_DIST_MAX = 120.0f;
static const float ORBIT_PITCH_LIMIT = 85.0f;        // 度
static const float ORBIT_KEY_SPEED = 50.0f;        // 度/秒（与飞船模式-3 的键位同速）
static const float ORBIT_MOUSE_SENS = 0.2f;         // 度/像素

// ---- HDR 目标 ----
// FBO 与颜色纹理直接用 Globals.h 的 hdrFBO / hdrColorBuffer（Sm:73），不再另立变量
void ReBuildHDRTarget(int width, int height);


// ---- 资源 ----
unsigned int MakeFullscreenQuad();
unsigned int LoadEquirectHDR(const char* path);
unsigned int MakeHDRTarget(int width, int height);


// 全屏四边形：两个三角形铺满 [-1,1]^2，顶点位置直接当裁剪空间坐标使用
//unsigned int MakeFullscreenQuad()
//{
//    const float verts[] = {
//        -1.0f, -1.0f,   1.0f, -1.0f,   1.0f,  1.0f,
//        -1.0f, -1.0f,   1.0f,  1.0f,  -1.0f,  1.0f,
//    };
//
//    unsigned int vao = 0;
//    unsigned int vbo = 0;
//    glGenVertexArrays(1, &vao);
//    glGenBuffers(1, &vbo);
//    glBindVertexArray(vao);
//    glBindBuffer(GL_ARRAY_BUFFER, vbo);
//    glBufferData(GL_ARRAY_BUFFER, sizeof(verts), verts, GL_STATIC_DRAW);
//    glEnableVertexAttribArray(0);
//    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 2 * sizeof(float), (void*)0);
//    glBindVertexArray(0);
//
//    return vao;
//}

// 等距柱状投影 HDR。与 SpaceShip 用的是同一张图，方便对照观感
//unsigned int LoadEquirectHDR(const char* path)
//{
//    stbi_set_flip_vertically_on_load(true);
//
//    int width = 0;
//    int height = 0;
//    int channels = 0;
//    float* data = stbi_loadf(path, &width, &height, &channels, 3);
//    if (!data)
//    {
//        std::cout << "[BlackHole] 读不到 HDR：" << path << "\n";
//        return 0;
//    }
//
//    unsigned int tex = 0;
//    glGenTextures(1, &tex);
//    glBindTexture(GL_TEXTURE_2D, tex);
//    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB16F, width, height, 0, GL_RGB, GL_FLOAT, data);
//    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_REPEAT);          // 经度方向要能环回
//    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);   // 纬度方向不能环回
//    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
//    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
//    stbi_image_free(data);
//
//    std::cout << "[BlackHole] HDR 载入：" << width << " x " << height << "\n";
//    return tex;
//}

// HDR 目标：只要颜色附件。本 demo 全是全屏 pass，没有深度需求
//unsigned int MakeHDRTarget(int width, int height)
//{
//    glGenTextures(1, &hdrColorBuffer);
//    glBindTexture(GL_TEXTURE_2D, hdrColorBuffer);
//    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
//    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
//    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
//    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
//    ReBuildHDRTarget(width, height);
//
//    glGenFramebuffers(1, &hdrFBO);
//    glBindFramebuffer(GL_FRAMEBUFFER, hdrFBO);
//    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, hdrColorBuffer, 0);
//    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
//        std::cout << "[BlackHole] HDR 目标不完整\n";
//    glBindFramebuffer(GL_FRAMEBUFFER, 0);
//
//    return hdrFBO;
//}

int main()
{
    glfwInit();
    glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR, 3);
    glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR, 3);
    glfwWindowHint(GLFW_OPENGL_PROFILE, GLFW_OPENGL_CORE_PROFILE);

    GLFWwindow* window = glfwCreateWindow(SCR_WIDTH, SCR_HEIGHT, "BlackHole (demo)", NULL, NULL);
    if (!window)
    {
        std::cout << "[BlackHole] 创建窗口失败\n";
        glfwTerminate();
        return -1;
    }
    glfwMakeContextCurrent(window);
    glfwSwapInterval(1);

    if (!gladLoadGLLoader((GLADloadproc)glfwGetProcAddress))
    {
        std::cout << "[BlackHole] glad 初始化失败\n";
        return -1;
    }

    std::cout << "[BlackHole] GL_VENDOR   : " << glGetString(GL_VENDOR) << "\n";
    std::cout << "[BlackHole] GL_RENDERER : " << glGetString(GL_RENDERER) << "\n";

    glfwSetInputMode(window, GLFW_CURSOR, GLFW_CURSOR_DISABLED);   // 与飞船一致（29.0:112）
    glfwSetFramebufferSizeCallback(window, framebuffer_size_callback);
    glfwSetWindowFocusCallback(window, window_focus_callback);
    glfwSetCursorPosCallback(window, mouse_callback);
    glfwSetScrollCallback(window, scroll_callback);


    glDisable(GL_DEPTH_TEST);
    glDisable(GL_CULL_FACE);

    // 透镜参数：按报告 §7 的标定取 GM = Rs（即 k = 2）。
    // 此刻黑洞半径 1、相机距离 18，则影子半径 2.688，屏幕直径约 216 像素（见验收）。
    const float lensRs = 1.0f;
    const float lensGM = lensRs;      // k = 2GM/Rs = 2
    const float lensStep = 0.2f;        // 以 Rs 为单位，与报告标定一致
    const float lensEscape = 30.0f;       // 逃逸半径：远场尾巴丢不到 1%
    const int   lensMaxSteps = 1024;    // 256 会被截断

    unsigned int quadVAO = MakeFullscreenQuad();
    unsigned int envTex = LoadEquirectHDR("res/texture/hdr/space_fox.hdr");

    Shader blackHoleShader("res/shader/01_BlackHole/fullscreen_ver.shader",
        "res/shader/01_BlackHole/blackhole_frag4.0.shader");
    Shader compositeShader("res/shader/01_BlackHole/fullscreen_ver.shader",
        "res/shader/01_BlackHole/composite_frag.shader");

    Shader bloomDownShader("res/shader/01_BlackHole/fullscreen_ver.shader",
        "res/shader/01_BlackHole/bloom_down_frag.shader");

    Shader bloomUpShader("res/shader/01_BlackHole/fullscreen_ver.shader",
        "res/shader/01_BlackHole/bloom_up_frag.shader");

    int fbWidth = 0;
    int fbHeight = 0;
    glfwGetFramebufferSize(window, &fbWidth, &fbHeight);
    MakeHDRTarget(fbWidth, fbHeight);

    std::cout << "[BlackHole] 目标分辨率 " << fbWidth << " x " << fbHeight << "\n";

    const glm::vec3 holePos(0.0f);

    // 起始视角：与 Globals.h 的默认值 0/0 相比，稍微偏一点更好看
    orbitYaw = 20.0f;
    orbitPitch = 8.0f;
    float diskTime = 0.0f;      // 吸积盘的动画时钟

    while (!glfwWindowShouldClose(window))
    {
        // 计算帧时间（照 SpaceShip29.0.cpp 主循环那三行）
        float currentFrame = static_cast<float>(glfwGetTime());
        deltaTime = currentFrame - lastFrame;
        lastFrame = currentFrame;
        diskTime += deltaTime;

        glfwPollEvents();
        processInput(window);

        // ---- 轨道相机：算位置，再把共享相机对象摆好 ----
                // 球坐标（角度单位是度）
        float yawRad = glm::radians(orbitYaw);
        float pitchRad = glm::radians(orbitPitch);
        glm::vec3 camPos = holePos + glm::vec3(
            orbitDist * std::cos(pitchRad) * std::sin(yawRad),
            orbitDist * std::sin(pitchRad),
            orbitDist * std::cos(pitchRad) * std::cos(yawRad));

        camera.Position = camPos;
        camera.Front = glm::normalize(holePos - camPos);
        camera.Right = glm::normalize(glm::cross(camera.Front, camera.WorldUp));
        camera.Up = glm::normalize(glm::cross(camera.Right, camera.Front));
        camera.SyncOrientFromVectors();   // 由向量反解 Orient（Camera_ver2.cpp:108）

        float aspect = windowwidth / static_cast<float>(windowheight);
        glm::mat4 projection = glm::perspective(glm::radians(camera.Fov), aspect, 0.1f, 2000.0f);
        glm::mat4 view = camera.GetViewMatrix();
        glm::mat4 invViewProj = glm::inverse(projection * view);

        // ---- pass 1：射线（本块只采样环境，B1-b 在这里加弯曲）----
        glBindFramebuffer(GL_FRAMEBUFFER, hdrFBO);
        glViewport(0, 0, windowwidth, windowheight);
        glClear(GL_COLOR_BUFFER_BIT);

        blackHoleShader.use();
        blackHoleShader.setFloat("uRs", lensRs);
        blackHoleShader.setFloat("uGM", lensGM);
        blackHoleShader.setFloat("uStep", lensStep);
        blackHoleShader.setFloat("uEscape", lensEscape);
        blackHoleShader.setInt("uMaxSteps", lensMaxSteps);
        blackHoleShader.setFloat("uDiskInnerRs", 2.7f);
        blackHoleShader.setFloat("uDiskOuterRs", 5.0f);
        blackHoleShader.setFloat("uDiskTime", diskTime);
        blackHoleShader.setFloat("uDiskIntensity", 6.0f);     // 首调旋钮
        blackHoleShader.setFloat("uTwist", 3.0f);
        blackHoleShader.setFloat("uDiskThickness", 0.25f);    // 盘厚（Rs）
        blackHoleShader.setFloat("uSigma", 8.0f);             // 吸收系数 → 通透度
        blackHoleShader.setFloat("uDustLo", 0.40f);           // 尘埃窗口
        blackHoleShader.setFloat("uDustHi", 0.60f);
        blackHoleShader.setFloat("uDustPower", 2.0f);         // 螺旋强度，观感靠它
        blackHoleShader.setFloat("uSpinRate", 1.0f);        // 刚性转速，恢复原来的"快"
        blackHoleShader.setFloat("uShear", 0.10f);          // 差速剪切强度
        blackHoleShader.setFloat("uDustLifetime", 20.0f);    // 每层寿命（秒）
        blackHoleShader.setMat4("invViewProj", invViewProj);
        blackHoleShader.setVec3("camPos", camPos);
        blackHoleShader.setInt("envMap", 0);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, envTex);
        glBindVertexArray(quadVAO);
        glDrawArrays(GL_TRIANGLES, 0, 6);


        // ---- mip 链 bloom：下采样（第 0 级含阈值 + Karis 平均）----
        glDisable(GL_BLEND);
        bloomDownShader.use();
        bloomDownShader.setInt("srcTexture", 0);
        bloomDownShader.setFloat("uThreshold", 1.2f);
        glActiveTexture(GL_TEXTURE0);
        for (int i = 0; i < BLOOM_LEVELS; i++)
        {
            glBindFramebuffer(GL_FRAMEBUFFER, bhBloomFBO[i]);
            glViewport(0, 0, bhBloomW[i], bhBloomH[i]);
            glBindTexture(GL_TEXTURE_2D, (i == 0) ? hdrColorBuffer : bhBloomTex[i - 1]);
            bloomDownShader.setBool("uFirstPass", (i == 0));
            glBindVertexArray(quadVAO);
            glDrawArrays(GL_TRIANGLES, 0, 6);
        }

        // ---- 上采样：从最粗一级往上加法累加 ----
        glEnable(GL_BLEND);
        glBlendFunc(GL_ONE, GL_ONE);
        bloomUpShader.use();
        bloomUpShader.setInt("srcTexture", 0);
        glActiveTexture(GL_TEXTURE0);
        for (int i = BLOOM_LEVELS - 1; i > 0; i--)
        {
            glBindFramebuffer(GL_FRAMEBUFFER, bhBloomFBO[i - 1]);
            glViewport(0, 0, bhBloomW[i - 1], bhBloomH[i - 1]);
            glBindTexture(GL_TEXTURE_2D, bhBloomTex[i]);
            glBindVertexArray(quadVAO);
            glDrawArrays(GL_TRIANGLES, 0, 6);
        }
        glDisable(GL_BLEND);


        // ---- pass 2：tonemap 到屏幕 ----
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        glViewport(0, 0, windowwidth, windowheight);
        glClear(GL_COLOR_BUFFER_BIT);

        compositeShader.use();
        compositeShader.setInt("sceneTexture", 0);
        compositeShader.setInt("bloomTexture", 1);
        compositeShader.setFloat("exposure", 1.0f);
        //compositeShader.setFloat("bloomStrength", 0.0f);   // B1-d 接上 mip 链后改为 0.6
        compositeShader.setFloat("bloomStrength", 0.6f);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, hdrColorBuffer);
        //glActiveTexture(GL_TEXTURE1);
        //glBindTexture(GL_TEXTURE_2D, hdrColorBuffer);
        glActiveTexture(GL_TEXTURE1);
        glBindTexture(GL_TEXTURE_2D, bhBloomTex[0]);
        glBindVertexArray(quadVAO);
        glDrawArrays(GL_TRIANGLES, 0, 6);

        glfwSwapBuffers(window);
    }

    glDeleteVertexArrays(1, &quadVAO);
    glDeleteFramebuffers(1, &hdrFBO);
    glDeleteTextures(1, &hdrColorBuffer);

    for (int i = 0; i < BLOOM_LEVELS; i++)
    {
        if (bhBloomFBO[i]) glDeleteFramebuffers(1, &bhBloomFBO[i]);
        if (bhBloomTex[i]) glDeleteTextures(1, &bhBloomTex[i]);
    }

    glDeleteTextures(1, &envTex);
    glfwTerminate();

    return 0;
}


// FBO 与颜色纹理直接用 Globals.h 的 hdrFBO / hdrColorBuffer（Sm:73），不再另立变量

void ReBuildHDRTarget(int width, int height)
{
    if (hdrColorBuffer == 0)
        return;

    glBindTexture(GL_TEXTURE_2D, hdrColorBuffer);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, width, height, 0, GL_RGBA, GL_FLOAT, NULL);

    // Bloom 链重建
    ReBuildBloomChain(width, height);
}


// mip 链的纹理与 FBO：首建后只重设尺寸，窗口拉伸时由 framebuffer 回调间接触发
void ReBuildBloomChain(int width, int height)
{
    int w = width / 2;
    int h = height / 2;

    for (int i = 0; i < BLOOM_LEVELS; i++)
    {
        if (w < 1) w = 1;
        if (h < 1) h = 1;

        bhBloomW[i] = w;
        bhBloomH[i] = h;

        if (bhBloomTex[i] == 0)
        {
            glGenTextures(1, &bhBloomTex[i]);
            glBindTexture(GL_TEXTURE_2D, bhBloomTex[i]);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

        }
        else
        {
            glBindTexture(GL_TEXTURE_2D, bhBloomTex[i]);
        }
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, w, h, 0, GL_RGBA, GL_FLOAT, NULL);


        // 必须在存储分配之后才建 FBO 并检查，否则是 INCOMPLETE_ATTACHMENT 假报警
        if (bhBloomFBO[i] == 0)
        {
            glGenFramebuffers(1, &bhBloomFBO[i]);
            glBindFramebuffer(GL_FRAMEBUFFER, bhBloomFBO[i]);
            glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, bhBloomTex[i], 0);
            if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
                std::cout << "[BlackHole] bloom 第 " << i << " 级不完整\n";
            glBindFramebuffer(GL_FRAMEBUFFER, 0);
        }


        w /= 2;
        h /= 2;
    }
}


// ---- 回调：除注明处外与 SpaceShip29.0.cpp 逐字一致 ----

// 复制自 SpaceShip29.0.cpp:1277。唯一改动：rebuildFramebuffers 改成 ReBuildHDRTarget
void framebuffer_size_callback(GLFWwindow* window, int width, int height)
{
    glViewport(0, 0, width, height); // glViewport 用于设置视口大小

    windowwidth = width;
    windowheight = height;

    ReBuildHDRTarget(width, height); // 重新设定 HDR 目标的尺寸

    lastX = width / 2.0f;
    lastY = height / 2.0f;
}

// 复制自 SpaceShip29.0.cpp:1634，一字未改
void window_focus_callback(GLFWwindow* window, int focused)
{
    if (focused == GLFW_TRUE)
    {
        firstMouse = true;
    }
}

// 复制自 SpaceShip29.0.cpp:1643。唯一改动：末尾把 camera.ProcessMouseMovement
// 换成累加轨道角（本 demo 是绕黑洞转，不是自由视角）
void mouse_callback(GLFWwindow* window, double xposIn, double yposIn)
{
    float xpos = static_cast<float>(xposIn);
    float ypos = static_cast<float>(yposIn);

    if (firstMouse)
    {
        lastX = xpos;
        lastY = ypos;
        firstMouse = false;
    }

    float xoffset = xpos - lastX;
    float yoffset = lastY - ypos;

    lastX = xpos;
    lastY = ypos;

    // 与飞船一致：必须放在 lastX/lastY 更新【之后】，否则切回捕获时光标会跳一大步
    if (currentMode != MODE_FOLLOW)
    {
        // orbitYaw / orbitPitch 是【度】，与飞船模式-3 同一口径
        orbitYaw -= xoffset * ORBIT_MOUSE_SENS;
        orbitPitch -= yoffset * ORBIT_MOUSE_SENS;

        if (orbitPitch > ORBIT_PITCH_LIMIT)
            orbitPitch = ORBIT_PITCH_LIMIT;
        if (orbitPitch < -ORBIT_PITCH_LIMIT)
            orbitPitch = -ORBIT_PITCH_LIMIT;
    }
}

// 复制自 SpaceShip29.0.cpp:1670，一字未改（改的是 camera.Fov，所以投影必须用 camera.Fov）
void scroll_callback(GLFWwindow* window, double xoffset, double yoffset)
{
    camera.ProcessMouseScroll(static_cast<float>(yoffset));
}

// 与 SpaceShip29.0.cpp:1291 同名同签名。
// 保留：ESC 退出、TAB 切光标捕获；去掉：1/2/3 相机模式、T 折跃（依赖 ship / gWarp）；
// 新增：[ 与 ] 调轨道半径（轨道相机没有平移需求，故不保留 WASD）
void processInput(GLFWwindow* window)
{
    if (glfwGetKey(window, GLFW_KEY_ESCAPE) == GLFW_PRESS)
        glfwSetWindowShouldClose(window, true);

    // 复制自 SpaceShip29.0.cpp:1465
    if (glfwGetKey(window, GLFW_KEY_TAB) == GLFW_PRESS && !tabKeyPressed)
    {
        tabKeyPressed = true;
        if (cursorLocked)
        {
            glfwSetInputMode(window, GLFW_CURSOR, GLFW_CURSOR_NORMAL);
            cursorLocked = false;
        }
        else
        {
            glfwSetInputMode(window, GLFW_CURSOR, GLFW_CURSOR_DISABLED);
            cursorLocked = true;
            firstMouse = true;
        }
    }
    if (glfwGetKey(window, GLFW_KEY_TAB) == GLFW_RELEASE)
    {
        tabKeyPressed = false;
    }

    // 键盘环视：小键盘 4/6 转水平、8/2 转俯仰（与飞船模式-3 的键位一致）
    if (glfwGetKey(window, GLFW_KEY_KP_4) == GLFW_PRESS)
        orbitYaw -= ORBIT_KEY_SPEED * deltaTime;
    if (glfwGetKey(window, GLFW_KEY_KP_6) == GLFW_PRESS)
        orbitYaw += ORBIT_KEY_SPEED * deltaTime;
    if (glfwGetKey(window, GLFW_KEY_KP_8) == GLFW_PRESS)
        orbitPitch -= ORBIT_KEY_SPEED * deltaTime;
    if (glfwGetKey(window, GLFW_KEY_KP_2) == GLFW_PRESS)
        orbitPitch += ORBIT_KEY_SPEED * deltaTime;

    if (orbitPitch > ORBIT_PITCH_LIMIT)
        orbitPitch = ORBIT_PITCH_LIMIT;
    if (orbitPitch < -ORBIT_PITCH_LIMIT)
        orbitPitch = -ORBIT_PITCH_LIMIT;


    // 轨道半径：[ 拉远，] 拉近（按住连续生效）
    if (glfwGetKey(window, GLFW_KEY_LEFT_BRACKET) == GLFW_PRESS)
    {
        orbitDist *= (1.0f + 1.5f * deltaTime);
        if (orbitDist > ORBIT_DIST_MAX)
            orbitDist = ORBIT_DIST_MAX;
    }
    if (glfwGetKey(window, GLFW_KEY_RIGHT_BRACKET) == GLFW_PRESS)
    {
        orbitDist /= (1.0f + 1.5f * deltaTime);
        if (orbitDist < ORBIT_DIST_MIN)
            orbitDist = ORBIT_DIST_MIN;
    }
}


// ---- 资源 ----

// 全屏四边形：两个三角形铺满 [-1,1]^2，顶点位置直接当裁剪空间坐标使用
unsigned int MakeFullscreenQuad()
{
    const float verts[] = {
        -1.0f, -1.0f,   1.0f, -1.0f,   1.0f,  1.0f,
        -1.0f, -1.0f,   1.0f,  1.0f,  -1.0f,  1.0f,
    };

    unsigned int vao = 0;
    unsigned int vbo = 0;
    glGenVertexArrays(1, &vao);
    glGenBuffers(1, &vbo);
    glBindVertexArray(vao);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof(verts), verts, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 2 * sizeof(float), (void*)0);
    glBindVertexArray(0);

    return vao;
}

// 等距柱状投影 HDR。与 SpaceShip 用的是同一张图，方便对照观感
unsigned int LoadEquirectHDR(const char* path)
{
    stbi_set_flip_vertically_on_load(true);

    int width = 0;
    int height = 0;
    int channels = 0;
    float* data = stbi_loadf(path, &width, &height, &channels, 3);
    if (!data)
    {
        std::cout << "[BlackHole] 读不到 HDR：" << path << "\n";
        return 0;
    }

    unsigned int tex = 0;
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB16F, width, height, 0, GL_RGB, GL_FLOAT, data);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_REPEAT);          // 经度方向要能环回
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);   // 纬度方向不能环回
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    stbi_image_free(data);

    std::cout << "[BlackHole] HDR 载入：" << width << " x " << height << "\n";
    return tex;
}

// HDR 目标：只要颜色附件。本 demo 全是全屏 pass，没有深度需求
unsigned int MakeHDRTarget(int width, int height)
{
    glGenTextures(1, &hdrColorBuffer);
    glBindTexture(GL_TEXTURE_2D, hdrColorBuffer);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    ReBuildHDRTarget(width, height);

    glGenFramebuffers(1, &hdrFBO);
    glBindFramebuffer(GL_FRAMEBUFFER, hdrFBO);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, hdrColorBuffer, 0);
    if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
        std::cout << "[BlackHole] HDR 目标不完整\n";
    glBindFramebuffer(GL_FRAMEBUFFER, 0);

    return hdrFBO;
}

#endif