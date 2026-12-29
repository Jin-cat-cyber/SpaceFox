#version 330 core
out vec4 FragColor;
in vec2 TexCoords;

// --- G-Buffer ---
uniform sampler2D gPosition;
uniform sampler2D gNormal;
uniform sampler2D gAlbedo;   // rgb=albedo, a=metallic
uniform sampler2D gPBR;      // r=roughness, g=ao, b=subpixel coverage, a=emission
uniform sampler2D ssao;
uniform samplerCube irradianceMap;
uniform samplerCube prefilterMap;
uniform sampler2D   brdfLUT;

uniform vec3 viewPos;

// 菲涅尔
uniform vec3  rimColor;
uniform float rimPower;
uniform float rimStrength;


// --- Point Light ---
struct PointLight {
    vec3 position;
    vec3 color;
    float constant;
    float linear;
    float quadratic;
};
#define NR_POINT_LIGHTS 1
uniform PointLight pointLights[NR_POINT_LIGHTS];



uniform float shininess;

// --- Shadows ---
uniform samplerCube depthMap;
uniform vec3 lightPos;
uniform float far_plane;
uniform bool shadows;
uniform bool PCSS;
uniform bool ssaoEnabled;

// --- 行星次级光源（路线 0）---
// uPlanetBounce = 0 时下面那一项恒加 0，画面与未接入逐像素一致。
uniform float uPlanetBounce;        // 0 = 关；1 = 正常；再大只用于肉眼观察
uniform vec3  uPlanetCenter;        // 行星球心（世界空间）
uniform float uPlanetRadius;        // 行星半径
uniform float uPlanetAlbedo;        // 行星反照率
uniform vec3  uPlanetSunIrradiance; // 太阳在**行星**处产生的辐照度（CPU 侧算好，已含距离衰减）

uniform samplerCube depthDynMap;

float ShadowDepthMin(vec3 dir) {
    
    //return min(texture(depthMap, dir).r, texture(depthDynMap, dir).r);
    return texture(depthMap, dir).r;
}

// --- Shadows Func --- 
//float ShadowCalculation(vec3 fragPos);
float ShadowCalculationPCF(vec3 fragPos, vec3 normal);
float ShadowCalculationPCSS(vec3 fragPos, vec3 normal);


const float PI = 3.14159265359;

// === PBR BRDF ===
float DistributionGGX(vec3 N, vec3 H, float roughness);
float GeometrySchlickGGX(float NdotV, float roughness);
float GeometrySmith(vec3 N, vec3 V, vec3 L, float roughness);
vec3 fresnelSchlick(float cosTheta, vec3 F0);
vec3 fresnelSchlickRoughness(float cosTheta, vec3 F0, float roughness);



void main()
{
    vec3 FragPos   = texture(gPosition, TexCoords).rgb;
    vec3 Normal    = texture(gNormal, TexCoords).rgb;
    vec3 albedo    = texture(gAlbedo, TexCoords).rgb;
    float metallic = texture(gAlbedo, TexCoords).a;
    vec4 pbr       = texture(gPBR, TexCoords);
    float roughness= pbr.r;
    float ao       = pbr.g;
    float emission = pbr.a;

    vec3 N = normalize(Normal);
    vec3 V = normalize(viewPos - FragPos);
    vec3 F0 = mix(vec3(0.04), albedo, metallic);
    vec3 R = reflect(-V, N);

    //float shadow = shadows ? ShadowCalculation(FragPos, norm) : 0.0;
    float shadow = shadows ? PCSS ? ShadowCalculationPCSS(FragPos, N) : ShadowCalculationPCF(FragPos, N) : 0.0;
    //float shadow = ShadowCalculation(FragPos);

    vec3 Lo = vec3(0.0);
    for (int i = 0; i < NR_POINT_LIGHTS; ++i)
    {
        vec3 L = normalize(pointLights[i].position - FragPos);
        vec3 H = normalize(V + L);
        float distance = length(pointLights[i].position - FragPos);
        float attenuation = 1.0 / (pointLights[i].constant
                                 + pointLights[i].linear * distance
                                 + pointLights[i].quadratic * distance * distance);
        vec3 radiance = pointLights[i].color * attenuation;

        float NDF = DistributionGGX(N, H, roughness);
        float G   = GeometrySmith(N, V, L, roughness);
        vec3  F   = fresnelSchlick(clamp(dot(H, V), 0.0, 1.0), F0);
        vec3 kS = F;
        vec3 kD = (vec3(1.0) - kS) * (1.0 - metallic);
        
        float NdotL = max(dot(N, L), 0.0);
        vec3 specular = (NDF * G * F) / max(4.0 * max(dot(N, V), 0.0) * NdotL, 0.0001);

        float lightShadow = (i == 0) ? shadow : 0.0;   // 只有太阳(第0个)投阴影
        Lo += (kD * albedo / PI + specular) * radiance * NdotL * (1.0 - lightShadow);
    }

    //IBL
    vec3 F  = fresnelSchlickRoughness(max(dot(N, V), 0.0), F0, roughness);
    vec3 kS = F;
    vec3 kD = (1.0 - kS) * (1.0 - metallic);

    vec3 irradiance = texture(irradianceMap, N).rgb;
    vec3 diffuse    = irradiance * 2.0 * albedo;

    const float MAX_REFLECTION_LOD = 4.0;
    vec3 prefilteredColor = textureLod(prefilterMap, R, roughness * MAX_REFLECTION_LOD).rgb;
    vec2 brdf = texture(brdfLUT, vec2(max(dot(N, V), 0.0), roughness)).rg;
    vec3 specular = prefilteredColor * (F * brdf.x + brdf.y);

    vec3 ambient = (kD * diffuse + specular) * ao;

    // 太空背光面 irradiance 趋近于 0，会死黑；加一层极微弱星野环境光（深蓝）让暗面可读
    vec3 spaceAmbient = vec3(0.02, 0.03, 0.05);
    
    ambient += spaceAmbient * albedo * (1.0 - metallic);

    
    // --- 行星次级光源（路线 0）：把行星当成一块受太阳照射的解析亮盘 ---
    // 亮盘在 P 点产生的辐照度 E = PI * L_p * sin^2(theta)，其中 sin(theta) = R_p / d。
    // 其中 L_p = (rho_p / PI) * E_sun(行星) 是亮盘自身的出射辐亮度（兰伯特反射）。
    // 再乘 cos 因子：背向行星的那一面拿不到这块盘的光 —— 这正是它相对常数 spaceAmbient 的意义。
    vec3  toPlanet  = uPlanetCenter - FragPos;
    float dPlanet   = max(length(toPlanet), 1e-4);
    vec3  dirPlanet = toPlanet / dPlanet;
    float sinTheta  = clamp(uPlanetRadius / dPlanet, 0.0, 1.0);
    vec3  Lplanet   = (uPlanetAlbedo / PI) * uPlanetSunIrradiance;
    float planetCos = max(dot(N, dirPlanet), 0.0);
    vec3  Eplanet   = PI * Lplanet * (sinTheta * sinTheta) * planetCos;
    // 兰伯特出射 L_out = (rho/PI)·E，这里的 rho 是**着色点自身**的反照率
    ambient += (Eplanet * albedo / PI) * uPlanetBounce;

    // SSAO 启用判别
    float ssaoFactor = ssaoEnabled ? texture(ssao, TexCoords).r : 1.0;

    vec3 color = ambient * ssaoFactor + Lo;
    color += albedo * emission;

    // 菲涅尔边缘光：小行星轮廓
    vec3 Lsun = normalize(pointLights[0].position - FragPos);
    float rim = pow(1.0 - max(dot(N, V), 0.0), rimPower);
    //color += rimColor * rim * rimStrength;
    color += rimColor * rim * rimStrength * max(dot(N, Lsun), 0.0);

    FragColor = vec4(color, 1.0);
}


// 原始阴影计算
float ShadowCalculation(vec3 fragPos)
{
    vec3 fragToLight = fragPos - lightPos;
    float currentDepth = length(fragToLight);
    //float closestDepth = texture(depthMap, fragToLight).r * far_plane;
    float closestDepth = ShadowDepthMin(fragToLight) * far_plane;
    float bias = 21.0;
    return (currentDepth - bias > closestDepth) ? 1.0 : 0.0;
}


// --- PCF 阴影 ---
float ShadowCalculationPCF(vec3 fragPos, vec3 normal)
{
    fragPos += normal * 0.2;   // ← 加这行：小行星，中等值
    vec3 fragToLight = fragPos - lightPos;
    float currentDepth = length(fragToLight);
    //float closestDepth = texture(depthMap, fragToLight).r;
    float closestDepth = ShadowDepthMin(fragToLight);
    closestDepth *= far_plane;

    vec3 lightDir = normalize(lightPos - fragPos);

    vec3 sampleOffsetDirections[20] = vec3[]
    (
        vec3( 1,  1,  1), vec3( 1, -1,  1), vec3(-1, -1,  1), vec3(-1,  1,  1),
        vec3( 1,  1, -1), vec3( 1, -1, -1), vec3(-1, -1, -1), vec3(-1,  1, -1),
        vec3( 1,  1,  0), vec3( 1, -1,  0), vec3(-1, -1,  0), vec3(-1,  1,  0),
        vec3( 1,  0,  1), vec3(-1,  0,  1), vec3( 1,  0, -1), vec3(-1,  0, -1),
        vec3( 0,  1,  1), vec3( 0, -1,  1), vec3( 0, -1, -1), vec3( 0,  1, -1)
    );

    float shadow = 0.0;
    float bias = max(0.05 * (1.0 - dot(normal, lightDir)), 0.15);
    float viewDistance = length(viewPos - fragPos);
    float diskRadius = (1.0 + (viewDistance / far_plane)) / 25.0;

    for (int i = 0; i < 20; ++i)
    {
        //float d = texture(depthMap, fragToLight + sampleOffsetDirections[i] * diskRadius).r;
        float d = ShadowDepthMin(fragToLight + sampleOffsetDirections[i] * diskRadius);
        d *= far_plane;
        if (currentDepth - bias > d)
            shadow += 1.0;
    }
    shadow /= 20.0;

    return shadow;
}


// --- PCSS 阴影 --- 
float ShadowCalculationPCSS(vec3 fragPos, vec3 normal)
{
    vec3 baseDir = normalize(fragPos - lightPos);
    float receiverDepth = length(fragPos - lightPos);
    vec3 lightDir = normalize(lightPos - fragPos);
    float NdotL = dot(normal, lightDir);

    vec3 sampleDirs[20] = vec3[]
    (
        vec3( 1,  1,  1), vec3( 1, -1,  1), vec3(-1, -1,  1), vec3(-1,  1,  1),
        vec3( 1,  1, -1), vec3( 1, -1, -1), vec3(-1, -1, -1), vec3(-1,  1, -1),
        vec3( 1,  1,  0), vec3( 1, -1,  0), vec3(-1, -1,  0), vec3(-1,  1,  0),
        vec3( 1,  0,  1), vec3(-1,  0,  1), vec3( 1,  0, -1), vec3(-1,  0, -1),
        vec3( 0,  1,  1), vec3( 0, -1,  1), vec3( 0, -1, -1), vec3( 0,  1, -1)
    );

    // ==========================================
    // Stage 1: Blocker Search (with cone-base Z offset)
    // ==========================================
    float lightRadius = 120.0;
    float lightAngSize = atan(lightRadius / receiverDepth);
    float searchAngle = max(lightAngSize * 3.0, 0.03);
    searchAngle = min(searchAngle, 0.15);

    float blockerSum = 0.0;
    int blockerCount = 0;

    for (int i = 0; i < 16; ++i)
    {
        vec3 probeDir = normalize(baseDir + sampleDirs[i] * searchAngle);
        //float probeDepth = texture(depthMap, probeDir).r * far_plane;
        float probeDepth = ShadowDepthMin(probeDir) * far_plane;

        // cone-base Z offset: planar surface at angle appears deeper
        // zOffset = receiverDepth * (1/cos(angle) - 1) 约等于 receiverDepth * angle²/2
        float cosAngle = dot(baseDir, probeDir);
        float zOffset = receiverDepth * (1.0 / max(cosAngle, 0.85) - 1.0);

        if (probeDepth < receiverDepth - zOffset - 2.0)
        {
            blockerSum += probeDepth;
            blockerCount++;
        }
    }

    // fallback: fixed PCF
    if (blockerCount < 4)
    {
        float shadow = 0.0;
        float bias = max(0.05 * (1.0 - NdotL), 0.15);
        float viewDistance = length(viewPos - fragPos);
        float diskRadius = (1.0 + (viewDistance / far_plane)) / 25.0;

        for (int i = 0; i < 20; ++i)
        {
            vec3 probeDir = normalize(baseDir + sampleDirs[i] * diskRadius);
            //float d = texture(depthMap, probeDir).r * far_plane;
            float d = ShadowDepthMin(probeDir) * far_plane;
            if (receiverDepth - bias > d) shadow += 1.0;
        }
        shadow /= 20.0;
        return shadow;
    }

    float avgBlockerDepth = blockerSum / float(blockerCount);

    // ==========================================
    // Stage 2: Penumbra (0.9 attenuation from HLSL)
    // ==========================================
    float blockerDist = min(abs(avgBlockerDepth - receiverDepth) * 0.9, 400.0);
    float penumbra = atan(lightRadius * blockerDist / (avgBlockerDepth * receiverDepth));
    penumbra = clamp(penumbra, 0.01, 0.15);

    // ==========================================
    // Stage 3: PCF adaptive
    // ==========================================
    float shadow = 0.0;
    float bias = max(0.05 * (1.0 - NdotL), 0.15);

    for (int i = 0; i < 20; ++i)
    {
        vec3 probeDir = normalize(baseDir + sampleDirs[i] * penumbra);
        //float d = texture(depthMap, probeDir).r * far_plane;
        float d = ShadowDepthMin(probeDir) * far_plane;
        if (receiverDepth - bias > d) shadow += 1.0;
    }
    shadow /= 20.0;

    return shadow;
}


// === PBR BRDF ===
float DistributionGGX(vec3 N, vec3 H, float roughness)
{
    float a = roughness * roughness;
    float a2 = a * a;
    float NdotH = max(dot(N, H), 0.0);
    float NdotH2 = NdotH * NdotH;
    float denom = (NdotH2 * (a2 - 1.0) + 1.0);
    denom = PI * denom * denom;
    return a2 / denom;
}

float GeometrySchlickGGX(float NdotV, float roughness)
{
    float r = roughness + 1.0;
    float k = (r * r) / 8.0;
    return NdotV / (NdotV * (1.0 - k) + k);
}

float GeometrySmith(vec3 N, vec3 V, vec3 L, float roughness)
{
    float NdotV = max(dot(N, V), 0.0);
    float NdotL = max(dot(N, L), 0.0);
    return GeometrySchlickGGX(NdotV, roughness) * GeometrySchlickGGX(NdotL, roughness);
}

vec3 fresnelSchlick(float cosTheta, vec3 F0)
{
    return F0 + (1.0 - F0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

vec3 fresnelSchlickRoughness(float cosTheta, vec3 F0, float roughness)
{
    return F0 + (max(vec3(1.0 - roughness), F0) - F0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}
