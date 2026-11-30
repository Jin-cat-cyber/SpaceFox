#include "BloomMip.h"
#include <glad/glad.h>
#include <iostream>

namespace bloommip
{
    static const int LEVELS = 6;

    static unsigned int sFBO[LEVELS] = {};
    static unsigned int sTex[LEVELS] = {};
    static int          sW[LEVELS] = {};
    static int          sH[LEVELS] = {};
    static float        sThreshold = 20.0f;
    static float        sKnee = 0.2f;     // 软膝半宽 = sThreshold * sKnee；0 = 硬阈值

    void SetThreshold(float threshold)
    {
        sThreshold = threshold;
    }

    unsigned int Texture()
    {
        return sTex[0];
    }

    void Init(int width, int height)
    {
        int w = width / 2;
        int h = height / 2;

        for (int i = 0; i < LEVELS; i++)
        {
            if (w < 1) w = 1;
            if (h < 1) h = 1;

            sW[i] = w;
            sH[i] = h;

            if (sTex[i] == 0)
            {
                glGenTextures(1, &sTex[i]);
                glBindTexture(GL_TEXTURE_2D, sTex[i]);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
                glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
            }
            else
            {
                glBindTexture(GL_TEXTURE_2D, sTex[i]);
            }

            // 必须先分配存储，再建 FBO 并检查：顺序反了会报 INCOMPLETE_ATTACHMENT（假报警）
            glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA16F, w, h, 0, GL_RGBA, GL_FLOAT, NULL);

            if (sFBO[i] == 0)
            {
                glGenFramebuffers(1, &sFBO[i]);
                glBindFramebuffer(GL_FRAMEBUFFER, sFBO[i]);
                glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, sTex[i], 0);
                if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
                    std::cout << "[bloommip] 第 " << i << " 级不完整\n";
                glBindFramebuffer(GL_FRAMEBUFFER, 0);
            }

            w /= 2;
            h /= 2;
        }

        std::cout << "[bloommip] 链 " << sW[0] << "x" << sH[0]
            << " → " << sW[LEVELS - 1] << "x" << sH[LEVELS - 1]
            << "，阈值 " << sThreshold << "\n";
    }

    void Release()
    {
        for (int i = 0; i < LEVELS; i++)
        {
            if (sFBO[i]) { glDeleteFramebuffers(1, &sFBO[i]); sFBO[i] = 0; }
            if (sTex[i]) { glDeleteTextures(1, &sTex[i]); sTex[i] = 0; }
        }
    }

    void Pass(Shader& downShader, Shader& upShader, unsigned int sceneTexture, unsigned int quadVAO)
    {
        // 视口与开关状态按【真值】保存再还原：合成那一步自己不改视口，
        // 如果这里留在 15x9 那么合成会缩到屏幕一角。
        GLint vp[4];
        glGetIntegerv(GL_VIEWPORT, vp);
        const bool depthWasOn = (glIsEnabled(GL_DEPTH_TEST) == GL_TRUE);
        const bool blendWasOn = (glIsEnabled(GL_BLEND) == GL_TRUE);

        glDisable(GL_DEPTH_TEST);
        glDisable(GL_BLEND);

        // ---- 下采样：第 0 级含软膝阈值 + Karis 平均 ----
        downShader.use();
        downShader.setInt("srcTexture", 0);
        downShader.setFloat("uThreshold", sThreshold);
        downShader.setFloat("uKnee", sThreshold * sKnee);
        glActiveTexture(GL_TEXTURE0);

        for (int i = 0; i < LEVELS; i++)
        {
            glBindFramebuffer(GL_FRAMEBUFFER, sFBO[i]);
            glViewport(0, 0, sW[i], sH[i]);
            glBindTexture(GL_TEXTURE_2D, (i == 0) ? sceneTexture : sTex[i - 1]);
            downShader.setBool("uFirstPass", (i == 0));
            glBindVertexArray(quadVAO);
            glDrawArrays(GL_TRIANGLES, 0, 6);
        }

        // ---- 上采样：从最粗一级往上，加法累加到上一级 ----
        glEnable(GL_BLEND);
        glBlendFunc(GL_ONE, GL_ONE);
        upShader.use();
        upShader.setInt("srcTexture", 0);
        glActiveTexture(GL_TEXTURE0);

        for (int i = LEVELS - 1; i > 0; i--)
        {
            glBindFramebuffer(GL_FRAMEBUFFER, sFBO[i - 1]);
            glViewport(0, 0, sW[i - 1], sH[i - 1]);
            glBindTexture(GL_TEXTURE_2D, sTex[i]);
            glBindVertexArray(quadVAO);
            glDrawArrays(GL_TRIANGLES, 0, 6);
        }

        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        if (blendWasOn) glEnable(GL_BLEND); else glDisable(GL_BLEND);
        glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
        if (depthWasOn) glEnable(GL_DEPTH_TEST); else glDisable(GL_DEPTH_TEST);
        glViewport(vp[0], vp[1], vp[2], vp[3]);
    }
}