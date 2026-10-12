#version 330 core
layout (location = 0) out vec3 gPosition;
layout (location = 1) out vec3 gNormal;
layout (location = 2) out vec4 gAlbedo;
layout (location = 3) out vec4 gPBR;

in vec3 FragPos;
in vec2 TexCoords;
in vec3 WorldNormal;
in float SubPixelCoverage;

uniform sampler2D material_diffuse;   // 小行星贴图

void main()
{
    // gPosition = FragPos;
    // gNormal = normalize(WorldNormal);
    // vec4 texColor = texture(material_diffuse, TexCoords);
    // gAlbedoSpec.rgb = texColor.rgb;
    // gAlbedoSpec.a   = 0.3;  // 小行星固定镜面强度

    vec3 albedo = texture(material_diffuse, TexCoords).rgb;

    gPosition = FragPos;
    gNormal   = normalize(WorldNormal);
    gAlbedo   = vec4(albedo, 0.0);          // 小行星：非金属
    //gPBR      = vec4(0.9, 1.0, 0.0, 0.0);   // roughness=0.9, ao=1.0
    gPBR      = vec4(0.9, 1.0, SubPixelCoverage, 0.0);   // roughness=0.9, ao=1.0, b=亚像素覆盖率
}