#include <glad/glad.h>

#include "DebugView.h"

namespace debugview
{
	const char* Name(Mode mode)
	{
		switch (mode)
		{
		case Mode::Off: return "Off";
		case Mode::Hdr: return "Hdr (post-TAA)";
		case Mode::GPosition: return "G-Buffer Position";
		case Mode::GNormal: return "G-Buffer Normal";
		case Mode::GAlbedo: return "G-Buffer Albedo";
		case Mode::GPbr: return "G-Buffer PBR";
		case Mode::Depth: return "Depth";
		case Mode::Ssao: return "SSAO";
		case Mode::SsaoBlur: return "SSAO Blur";
		case Mode::Bloom: return "BloomMip";
		case Mode::TaaVelocity: return "TAA Velocity";
		case Mode::TaaHistory: return "TAA History";
		default: return "Unknown";
		}
	}

	Mode Next(Mode mode)
	{
		int next = static_cast<int>(mode) + 1;
		if (next >= static_cast<int>(Mode::Count))
			next = 0;
		return static_cast<Mode>(next);
	}

	void Pass(
		Shader& shader, 
		Mode mode, 
		unsigned int sourceTexture,
		int width, int height, 
		unsigned int quadVAO)
	{
		if (mode == Mode::Off || sourceTexture == 0 || width <= 0 || height <= 0)
			return;

		// 保存真实状态， 按真值恢复
		const GLboolean depthWas = glIsEnabled(GL_DEPTH_TEST);
		const GLboolean blendWas = glIsEnabled(GL_BLEND);
		GLboolean depthMaskWas = GL_TRUE;
		glGetBooleanv(GL_DEPTH_WRITEMASK, &depthMaskWas);

		GLint viewport[4];
		glGetIntegerv(GL_VIEWPORT, viewport);

		glViewport(0, 0, width, height);
		glDisable(GL_DEPTH_TEST);
		glDisable(GL_BLEND);
		glDepthMask(GL_FALSE);
		glBindFramebuffer(GL_FRAMEBUFFER, 0);

		shader.use();

		glActiveTexture(GL_TEXTURE0);
		glBindTexture(GL_TEXTURE_2D, sourceTexture);
		shader.setInt("uTex", 0);
		shader.setInt("uMode", static_cast<int>(mode));

		// GPosition 和 TAA Velocity 的数值范围不适合直接当颜色看。
		float scale = 1.0f;
		if (mode == Mode::GPosition)
			scale = 0.01f;
		else if (mode == Mode::TaaVelocity)
			scale = 10.0f;

		shader.setFloat("uScale", scale);
		shader.setFloat("uExposure", 1.0f);

		glBindVertexArray(quadVAO);
		glDrawArrays(GL_TRIANGLES, 0, 6);
		glBindVertexArray(0);

		glViewport(viewport[0], viewport[1], viewport[2], viewport[3]);
		glDepthMask(depthMaskWas);
		if (depthWas) glEnable(GL_DEPTH_TEST);
		else glDisable(GL_DEPTH_TEST);

		if (blendWas) glEnable(GL_BLEND); 
		else glDisable(GL_BLEND);
	}
}