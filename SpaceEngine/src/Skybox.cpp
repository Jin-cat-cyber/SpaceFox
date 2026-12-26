#include "Skybox.h"

Skybox::Skybox() : skyboxVAO(0), skyboxVBO(0), cubemapTexture(0)
{
}

// 旧构造函数，兼容老版本
Skybox::Skybox(unsigned int& SkyboxVAO, unsigned int& SkyboxVBO, unsigned int& CubemapTexture) :
	skyboxVAO(SkyboxVAO), skyboxVBO(SkyboxVBO), cubemapTexture(CubemapTexture)
{
	SkyboxInit();
}

// 新构造函数
Skybox::Skybox(unsigned int CubemapTexture) :
    skyboxVAO(0), skyboxVBO(0), cubemapTexture(CubemapTexture)
{
    SkyboxInit();
}

void Skybox::SkyboxInit()
{
    float skyboxVertices[] = {
        // positions          
        -1.0f,  1.0f, -1.0f,
        -1.0f, -1.0f, -1.0f,
         1.0f, -1.0f, -1.0f,
         1.0f, -1.0f, -1.0f,
         1.0f,  1.0f, -1.0f,
        -1.0f,  1.0f, -1.0f,

        -1.0f, -1.0f,  1.0f,
        -1.0f, -1.0f, -1.0f,
        -1.0f,  1.0f, -1.0f,
        -1.0f,  1.0f, -1.0f,
        -1.0f,  1.0f,  1.0f,
        -1.0f, -1.0f,  1.0f,

         1.0f, -1.0f, -1.0f,
         1.0f, -1.0f,  1.0f,
         1.0f,  1.0f,  1.0f,
         1.0f,  1.0f,  1.0f,
         1.0f,  1.0f, -1.0f,
         1.0f, -1.0f, -1.0f,

        -1.0f, -1.0f,  1.0f,
        -1.0f,  1.0f,  1.0f,
         1.0f,  1.0f,  1.0f,
         1.0f,  1.0f,  1.0f,
         1.0f, -1.0f,  1.0f,
        -1.0f, -1.0f,  1.0f,

        -1.0f,  1.0f, -1.0f,
         1.0f,  1.0f, -1.0f,
         1.0f,  1.0f,  1.0f,
         1.0f,  1.0f,  1.0f,
        -1.0f,  1.0f,  1.0f,
        -1.0f,  1.0f, -1.0f,

        -1.0f, -1.0f, -1.0f,
        -1.0f, -1.0f,  1.0f,
         1.0f, -1.0f, -1.0f,
         1.0f, -1.0f, -1.0f,
        -1.0f, -1.0f,  1.0f,
         1.0f, -1.0f,  1.0f
    };
    // spacebox VAO, VBO
    glGenVertexArrays(1, &skyboxVAO);
    glGenBuffers(1, &skyboxVBO);
    glBindVertexArray(skyboxVAO);
    glBindBuffer(GL_ARRAY_BUFFER, skyboxVBO);
    glBufferData(GL_ARRAY_BUFFER, sizeof(skyboxVertices), &skyboxVertices, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 3 * sizeof(float), (void*)0);

    glBindVertexArray(0);
}

void Skybox::Release()
{
    if (skyboxVAO) {
        glDeleteVertexArrays(1, &skyboxVAO);
        skyboxVAO = 0;
    }
    if (skyboxVBO) {
        glDeleteBuffers(1, &skyboxVBO);
        skyboxVBO = 0;
    }
    // cubemapTexture 由 IBL/环境贴图一侧持有，这里只借用，不删除。
}

void Skybox::SkyboxRender(Shader& spaceboxShader, Camera_ver2& camera, const glm::mat4& projection)
{
    // =================================
// ===== 天空盒（背景）=====
// =================================
    glDepthMask(GL_TRUE);    // 写入深度
    glDepthFunc(GL_LEQUAL);
    glDisable(GL_BLEND);

    spaceboxShader.use();
    glm::mat4 skyView = glm::mat4(glm::mat3(camera.GetViewMatrix())); // 移除平移
    spaceboxShader.setMat4("view", skyView);
    spaceboxShader.setMat4("projection", projection);

    glBindVertexArray(skyboxVAO);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_CUBE_MAP, cubemapTexture);
    glDrawArrays(GL_TRIANGLES, 0, 36);
    glBindVertexArray(0);

    glDepthFunc(GL_LESS);   // 恢复默认深度比较
    // ————————————————————————————————————————————————————————
    // ======= 天空盒绘制结束 ========
}
