#version 330 core
// demo 版：这里的全屏四边形只有 location 0（vec2 位置），没有纹理坐标属性，
//   所以 UV 由位置映射得到，与 01_BlackHole/fullscreen_ver.shader 同一套约定。
// 输出变量名必须是 TexCoords，两份 smaa 片元着色器都用这个名字。
layout (location = 0) in vec2 aPos;

out vec2 TexCoords;

void main()
{
    TexCoords = aPos * 0.5 + 0.5;
    gl_Position = vec4(aPos, 0.0, 1.0);
}