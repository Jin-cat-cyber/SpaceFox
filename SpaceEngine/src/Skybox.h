#pragma once
#include <glad/glad.h>
#include <glfw3.h>

#include <vector>
#include <glm/glm.hpp>
#include <glm/gtc/matrix_transform.hpp>
#include <glm/gtc/type_ptr.hpp>

#include "Shader.h"
#include "camera_ver2.h"

class Skybox
{
public:

	unsigned int skyboxVAO;
	unsigned int skyboxVBO;
	unsigned int cubemapTexture;

	Skybox();
	// 旧版本兼容构造：保留原签名，旧 SpaceShipXX 仍可使用
	Skybox(unsigned int& SkyboxVAO, unsigned int& SkyboxVBO, unsigned int& CubemapTexture);
	// 当前主线使用：VAO/VBO 由 Skybox 自己创建并持有；cubemapTexture 仍由 IBL 提供，不在这里释放
	explicit Skybox(unsigned int CubemapTexture);
	void SkyboxInit();
	void SkyboxRender(Shader& spaceboxShader, Camera_ver2& camera, const glm::mat4& projection);
	void Release();
};

