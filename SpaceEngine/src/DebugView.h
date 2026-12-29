#pragma once

#include "Shader.h"

namespace debugview
{
	enum class Mode
	{
		Off = 0,
		Hdr,
		GPosition,
		GNormal,
		GAlbedo,
		GPbr,
		Depth,
		Ssao,
		SsaoBlur,
		Bloom,
		TaaVelocity,
		TaaHistory,
		Count
	};

	const char* Name(Mode mode);
	Mode Next(Mode mode);

	// 只读调试显示：将 sourceTexture 画到默认帧缓冲。
	// 调用方负责保证 sourceTexture 当前有效；本模块不会清理或改写它。
	void Pass(
		Shader& shader, 
		Mode mode, 
		unsigned int sourceTexture, 
		int width, int height, 
		unsigned int quadVAO);
}

