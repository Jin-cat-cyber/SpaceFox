#version 330 core
layout (location = 0) in vec2 aPos;

void main()
{
    // NDC z = 1（远平面）：配合 GL_LEQUAL，只覆盖"深度 == 1"的背景像素。
    // 与天空盒的 pos.xyww 是同一个技巧 —— 这是本 pass 能正确被几何遮挡的唯一前提。
    gl_Position = vec4(aPos, 0.999999, 1.0);
}