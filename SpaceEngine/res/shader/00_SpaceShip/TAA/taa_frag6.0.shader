#version 330 core
out vec4 FragColor;

in vec2 TexCoords;

uniform sampler2D uScene;		// hdrColorBuffer:本帧已渲染的场景（RGBA16F 线性 HDR）
uniform sampler2D uDepth;
uniform sampler2D uHistory;		// 上一帧的累积结果（乒乓里 read 的那张，GL_LINEAR）
uniform sampler2D uVelocity;	// 舰体速度缓冲（a > 0.5 表示这个像素有速度可用）
uniform sampler2D uPrevDepth;

uniform mat4	uInvVPPrev;		// 上一帧 VP 的逆运算：把上一帧的深度反算成世界坐标
uniform mat4	uInvVP;			// 本帧 VP 的逆运算：实体支路反算世界坐标
uniform mat4	uVPPrev;		// 上一帧 VP （实体支路投回上一帧屏幕）
uniform mat4	uProjPrev;		// 上一帧投影	（天空支路投影方向）
uniform mat3	uOrientCur;		// 本帧朝向矩阵 R （列为 Right / Up / -Front）
uniform mat3	uSkyRot;		// 世界方向 -> 上一帧视角（上一帧 view 的左上 3x3）
uniform float	uTanHalfFov;	// 本帧实际用的 tan（fov/2）
uniform float	uAspect;		// 
uniform vec2	uScreenSize;	// 渲染分辨率（像素）
uniform int		uHasHistory;	// 0 = 本帧无有效历史
uniform vec3	uCamPos;		// 本帧相机位置
uniform vec3	uCamPosPrev;	// 上一帧相机位置（去遮挡检测用）
uniform vec2	uJitterPx;		// 本帧抖动（像素，cpp: gTaa.curJitter）
uniform vec2	uJitterPrevPx;	// 上一帧抖动（像素，cpp: gTaa.prevjitter）
uniform int		uDebugMode;	    // M：0=正常，1=历史UV偏移，2=历史采样，3=夹持/抗闪烁

//  解算器主体照 h3r2tic/rtoy-samples 的 assets/shaders/taa.glsl（main 分支，2026-12-15 读取）复现。
//  两处工程化适配：
//  1) 参考的 compute（image2D / imageStore）改成片元 pass（本工程仅 GL 3.3）；
//  2) 参考的 ENCODING_VARIANT 2 用 log(1+sqrt) 压缩存储；本工程 hdrColorBuffer 与历史都是
//     RGBA16F 线性数据，这里用恒等编码（等价 ENCODING_VARIANT 0），输入与历史同处线性域。
//  色彩换算照 assets/shaders/inc/color.inc 的 Rec.709 矩阵。

vec3 RGB_to_YCbCr(vec3 col)
{
	mat3 m = mat3(0.2126, 0.7152, 0.0722, -0.1146, -0.3854, 0.5, 0.5, -0.4542, -0.0458);
	return col * m;
}

vec3 YCbCr_to_RGB(vec3 col)
{
	mat3 m = mat3(1.0, 0.0, 1.5748, 1.0, -0.1873, -0.4681, 1.0, 1.8556, 0.0);
	return col * m;
}

//  Mitchell-Netravali 核（B = C = 1/3），参数与参考逐项一致。
float Mitchell_Netravali(float x)
{
	float B = 1.0/3.0;
	float C = 1.0/3.0;

	float ax = abs(x);
	if(ax < 1.0)
	{
		return ((12.0 - 9.0 * B - 6.0 * C) * ax * ax * ax
              + (-18.0 + 12.0 * B + 6.0 * C) * ax * ax
              + (6.0 - 2.0 * B)) / 6.0;
	}
	else if (ax < 2.0)
	{
		return ((-B - 6.0 * C) * ax * ax * ax
              + (6.0 * B + 30.0 * C) * ax * ax
              + (-12.0 * B - 48.0 * C) * ax
              + (8.0 * B + 24.0 * C)) / 6.0;
	}
	return 0.0;
}

//  当前帧重建（参考 fetch_center_filtered）：
//  参考式子为 dist = length(-jitter - vec2(x, y))，核中心在 -jitter。
//  本工程投影矩阵加抖动后，渲染内容相对未抖动位置位移 +uJitterPx 像素（上轮实测：
//  采样点取 TexCoords + jitter 才让整体位移下降），所以这里把核中心取在 +uJitterPx。
//  若阶段 1 静止位移反而变大，只翻转这一处的符号（uJitterPx 改成 -uJitterPx）。
vec3 fetch_center_filtered(ivec2 pix)
{
	ivec2 maxCoord = ivec2(uScreenSize) - 1;
	vec3 res = vec3(0.0);
	float wsum = 0.0;

	for (int y = -1; y <= 1; ++y)
	{
		for (int x = -1; x <= 1; ++x)
		{
			ivec2 src = clamp(pix + ivec2(x, y), ivec2(0), maxCoord);
            float dist = length(uJitterPx - vec2(float(x), float(y)));
            float wt = Mitchell_Netravali(dist);
            res += texelFetch(uScene, src, 0).rgb * wt;
            wsum += wt;
		}
	}

	return res / max(wsum, 1e-5);
}

//  参考的 CubicHermite 与 4x4 双三次历史采样（照抄系数）。
vec3 CubicHermite(vec3 A, vec3 B, vec3 C, vec3 D, float t)
{
    float t2 = t * t;
    float t3 = t * t * t;
    vec3 a = -A / 2.0 + (3.0 * B) / 2.0 - (3.0 * C) / 2.0 + D / 2.0;
    vec3 b = A - (5.0 * B) / 2.0 + 2.0 * C - D / 2.0;
    vec3 c = -A / 2.0 + C / 2.0;
    vec3 d = B;
    return a * t3 + b * t2 + c * t + d;
}


vec3 fetchHistoryPx(ivec2 pix)
{
	ivec2 maxCoord = ivec2(uScreenSize) - 1;
	return texelFetch(uHistory, clamp(pix, ivec2(0), maxCoord), 0).rgb;
}


vec3 BicubicHermiteTextureSample(vec2 P)
{
    vec2 pixel = P * uScreenSize + 0.5;
    vec2 frac = fract(pixel);
    ivec2 ipixel = ivec2(pixel) - 1;

    vec3 C00 = fetchHistoryPx(ipixel + ivec2(-1, -1));
    vec3 C10 = fetchHistoryPx(ipixel + ivec2( 0, -1));
    vec3 C20 = fetchHistoryPx(ipixel + ivec2( 1, -1));
    vec3 C30 = fetchHistoryPx(ipixel + ivec2( 2, -1));

    vec3 C01 = fetchHistoryPx(ipixel + ivec2(-1,  0));
    vec3 C11 = fetchHistoryPx(ipixel + ivec2( 0,  0));
    vec3 C21 = fetchHistoryPx(ipixel + ivec2( 1,  0));
    vec3 C31 = fetchHistoryPx(ipixel + ivec2( 2,  0));

    vec3 C02 = fetchHistoryPx(ipixel + ivec2(-1,  1));
    vec3 C12 = fetchHistoryPx(ipixel + ivec2( 0,  1));
    vec3 C22 = fetchHistoryPx(ipixel + ivec2( 1,  1));
    vec3 C32 = fetchHistoryPx(ipixel + ivec2( 2,  1));

    vec3 C03 = fetchHistoryPx(ipixel + ivec2(-1,  2));
    vec3 C13 = fetchHistoryPx(ipixel + ivec2( 0,  2));
    vec3 C23 = fetchHistoryPx(ipixel + ivec2( 1,  2));
    vec3 C33 = fetchHistoryPx(ipixel + ivec2( 2,  2));

    vec3 CP0X = CubicHermite(C00, C10, C20, C30, frac.x);
    vec3 CP1X = CubicHermite(C01, C11, C21, C31, frac.x);
    vec3 CP2X = CubicHermite(C02, C12, C22, C32, frac.x);
    vec3 CP3X = CubicHermite(C03, C13, C23, C33, frac.x);

    return CubicHermite(CP0X, CP1X, CP2X, CP3X, frac.y);
}

vec3 fetchHistoryCatmullRom(vec2 uv)
{
    return BicubicHermiteTextureSample(uv);
}

//  完整颜色的双线性历史（参考 fetchHistory：textureLod 走 GL_LINEAR）
vec3 fetchHistory(vec2 uv)
{
    return textureLod(uHistory, clamp(uv, vec2(0.0), vec2(1.0)), 0.0).rgb;
}

void main()
{
    ivec2 px = ivec2(gl_FragCoord.xy);

    //  当前帧重建值：3x3、Mitchell 核、核中心在 +uJitterPx。
    //  下面所有早退路径输出它，而不是单次抖动采样（历史失效时该像素也要有抗锯齿）。
    vec3 cur = fetch_center_filtered(px);

    float d = texture(uDepth, TexCoords).r;

    vec2 uvPrev;
    vec3 world = vec3(0.0);
    float curDist = 0.0;
    float prevCamDist = 0.0;

    if (d >= 1.0)
    {
        //  天空支路：深度恰为 1，反算世界坐标没有意义。天空只随朝向变，
        //  按朝向把它转到上一帧，再用上一帧投影投出去。
        vec2 ndc = TexCoords * 2.0 - 1.0;
        vec3 rc = vec3(ndc.x * uAspect * uTanHalfFov, ndc.y * uTanHalfFov, -1.0);
        vec3 dirCur = normalize(uOrientCur * rc);
        vec3 dirPrev = uSkyRot * dirCur;
        vec4 c = uProjPrev * vec4(dirPrev, 1.0);
        uvPrev = (c.xy / c.w) * 0.5 + 0.5;
    }
    else
    {
        //  实体支路：深度反算世界坐标，再用上一帧 VP 投到上一帧屏幕。
        vec4 wp = uInvVP * vec4(TexCoords * 2.0 - 1.0, d * 2.0 - 1.0, 1.0);

        world = wp.xyz / wp.w;
        curDist = length(world - uCamPos);
        prevCamDist = length(world - uCamPosPrev);
        vec4 c = uVPPrev * vec4(world, 1.0);
        uvPrev = (c.xy / c.w) * 0.5 + 0.5;

        //  舰体这类世界空间里在动的刚体用速度缓冲覆盖相机反投影的结果。
        vec4 vel = texture(uVelocity, TexCoords);
        if (vel.a > 0.5)
        {
            uvPrev = TexCoords + vel.xy;
        }

    }

    //  上一帧投影同样含它自己的抖动：深度 / 天空 / 速度三路给出的落点都是上一帧
    //  “抖动后”的位置；扣掉上一帧抖动得到上一帧未抖动坐标。
    //  深度检查要用“上一帧抖动后”的坐标，历史纹理则按像素中心累积。
    uvPrev -= uJitterPrevPx / uScreenSize;

    //  上一帧深度纹理里的实际采样坐标。
    vec2 uvPrevRendered = uvPrev + uJitterPrevPx / uScreenSize;

    //  历史查询目标：天空支路已经是当前像素中心 p；几何 / 速度支路在静态相机下
    //  得到的是 p - j_cur，需要把当前抖动加回去，落在历史纹理的像素中心 p。
    vec2 uvHist = uvPrev;
    if (d < 1.0)
    {
        uvHist += uJitterPx / uScreenSize;
    }

        //  [调试] 按 M 切换；只用于观察，不改正常路径的历史混合。
    //  mode 1：历史有效性原因；红=无历史标志，黄=UV越界，绿=天空深度失败，蓝=去遮挡失败，白=通过。
    //  mode 2：历史采样（夹持前）；历史验证通过后才能进入。
    //  mode 3：夹持/抗闪烁状态；R=是否发生夹持，G=anti-flicker 系数。

    //  失效帧（首帧 / 窗口尺寸变化 / 折跃传送那一帧）直接输出重建后的当前帧。
    //  alpha 写本帧混合权重（参考实现如此）；旧版 alpha 里的距离判据已挂起，新解算器不读历史 alpha。
    if (uHasHistory == 0)
    {
        FragColor = (uDebugMode == 1) ? vec4(1.0, 0.0, 0.0, 1.0) : vec4(cur, 1.0);
        return;
    }

    //  重投影落到画面外：该像素的历史不存在，直接输出当前帧。
    if (uvHist.x < 0.0 || uvHist.x > 1.0 || uvHist.y < 0.0 || uvHist.y > 1.0)
    {
        FragColor = (uDebugMode == 1) ? vec4(1.0, 1.0, 0.0, 1.0) : vec4(cur, 1.0);
        return;
    }

    vec2 pxStep = 1.0 / uScreenSize;

    //  天空侧：邻域里只要还有一个纹素是天空，就承认历史（只否掉 9 个纹素全是几何的情形）。
    if (d >= 1.0)
    {
        bool anySky = false;
        for (int y = -1; y <= 1 && !anySky; ++y)
        {
            for (int x = -1; x <= 1; ++x)
            {
                //if (texture(uPrevDepth, uvPrev + vec2(float(x), float(y)) * pxStep).r >= 1.0)
                if (texture(uPrevDepth, uvPrevRendered + vec2(float(x), float(y)) * pxStep).r >= 1.0)
                {
                    anySky = true;
                    break;
                }
            }
        }
        if (!anySky)
        {
            FragColor = (uDebugMode == 1) ? vec4(0.0, 1.0, 0.0, 1.0) : vec4(cur, 1.0);
            return;
        }
    }

    //  去遮挡：邻域里只要有一个纹素与当前表面同源（到上一帧相机的距离在容差内），就承认历史。
    //  带速度的像素（舰体）跳过：它在世界空间里真的在动，速度缓冲才是它的答案。
    if (d < 1.0 && texture(uVelocity, TexCoords).a <= 0.5)
    {
        float tol = max(0.05 * prevCamDist, 2.0);
        bool matched = false;
        for (int y = -1; y <= 1 && !matched; ++y)
        {
            for (int x = -1; x <= 1; ++x)
            {
                //vec2 uvT = uvPrev + vec2(float(x), float(y)) * pxStep;
                vec2 uvT = uvPrevRendered + vec2(float(x), float(y)) * pxStep;
                float pd = texture(uPrevDepth, uvT).r;
                if (pd >= 1.0)
                {
                    continue;
                }
                vec4 pw = uInvVPPrev * vec4(uvT * 2.0 - 1.0, pd * 2.0 - 1.0, 1.0);
                if (abs(length(pw.xyz / pw.w - uCamPosPrev) - prevCamDist) <= tol)
                {
                    matched = true;
                    break;
                }
            }
        }
        if (!matched)
        {
            FragColor = (uDebugMode == 1) ? vec4(0.0, 0.0, 1.0, 1.0) : vec4(cur, 1.0);
            return;
        }
    }

    if (uDebugMode == 1)
    {
        FragColor = vec4(1.0, 1.0, 1.0, 1.0);
        return;
    }

    // ================= 以下照 taa.glsl 的 taa() 主体 =================

    vec3 center = RGB_to_YCbCr(cur);

    //  历史采样（参考默认分支）：绿色通道走 Catmull-Rom，完整颜色走双线性，
    //  再按绿色通道的比例缩放整条历史；随后转 YCbCr。
//    float history_g = fetchHistoryCatmullRom(uvPrev).y;
//    vec3 history_rgb = fetchHistory(uvPrev);
    
    float history_g = fetchHistoryCatmullRom(uvHist).y;
    vec3 history_rgb = fetchHistory(uvHist);
    
    if (history_rgb.y > 1e-5)
    {
        history_rgb *= history_g / history_rgb.y;
    }
    vec3 history = RGB_to_YCbCr(history_rgb);

    //  [调试] mode 2：夹持前的历史采样。
    if (uDebugMode == 2)
    {
        FragColor = vec4(history_rgb, 1.0);
        return;
    }

    //  3x3 高斯加权邻域统计（k = 1）。
    vec3 vsum = vec3(0.0);
    vec3 vsum2 = vec3(0.0);
    float wsum = 0.0;
    const int k = 1;
    ivec2 maxCoord = ivec2(uScreenSize) - 1;
    for (int y = -k; y <= k; ++y)
    {
        for (int x = -k; x <= k; ++x)
        {
            ivec2 src = clamp(px + ivec2(x, y), ivec2(0), maxCoord);
            vec3 neigh = RGB_to_YCbCr(texelFetch(uScene, src, 0).rgb);
            float w = exp(-3.0 * float(x * x + y * y) / float((k + 1) * (k + 1)));
            vsum += neigh * w;
            vsum2 += neigh * neigh * w;
            wsum += w;
        }
    }

    vec3 ex = vsum / wsum;
    vec3 ex2 = vsum2 / wsum;
    vec3 dev = sqrt(max(vec3(0.0), ex2 - ex * ex));

    float local_contrast = dev.x / (ex.x + 1e-5);

    //vec2 history_pixel = uvPrev * uScreenSize;
    vec2 history_pixel = uvHist * uScreenSize;
    float texel_center_dist = dot(vec2(1.0), abs(0.5 - fract(history_pixel)));

    float box_size = 1.0;
    box_size *= mix(0.5, 1.0, smoothstep(-0.1, 0.3, local_contrast));
    box_size *= mix(0.5, 1.0, clamp(1.0 - texel_center_dist, 0.0, 1.0));

    const float n_deviations = 1.5;
    vec3 nmin = mix(center, ex, box_size * box_size) - dev * box_size * n_deviations;
    vec3 nmax = mix(center, ex, box_size * box_size) + dev * box_size * n_deviations;

    vec3 clamped_history = clamp(history, nmin, nmax);

    // 
    //  阶段 3 实验：临时关闭颜色夹持，验证静态闪烁是否来自 clamp；仅用于诊断。
    //vec3 clamped_history = history;

//    //  参考式 blend_factor = mix(1.0, 1.0/12.0, reproj.z)；本工程无效历史已在上面早退，
//    //  走到这里的都是有效历史，因此取 reproj.z = 1（当前帧权重 1/12，即 11/12 历史）。
    float reprojZ = 1.0;
    float blend_factor = mix(1.0, 1.0 / 12.0, reprojZ);

//    //  参考式 blend_factor = mix(1.0, 1.0/12.0, reproj.z)；本工程无效历史已在上面早退，
//    //  走到这里的都是有效历史，因此取 reproj.z = 1（当前帧权重 1/12，即 11/12 历史）。
//    float reprojZ = 1.0;
//    float blend_factor = mix(1.0, 1.0 / 8.0, reprojZ);
    
    //  参考式 blend_factor = mix(1.0, 1.0/12.0, reproj.z)；本工程无效历史已在上面早退，
    //  走到这里的都是有效历史，因此取 reproj.z = 1。
    //  阶段 3 实验：当前帧权重从参考的 1/12 降到 1/20（更多历史），观察静态闪烁能否再降。
//    float reprojZ = 1.0;
//    float blend_factor = mix(1.0, 1.0 / 20.0, reprojZ);

    //  抗闪烁：历史靠近钳制边界时降低当前帧权重（Karis 讲稿 p45，参考实现原样）。
    float clamp_dist = min(abs(history.x - nmin.x), abs(history.x - nmax.x))
                     / max(max(history.x, ex.x), 1e-5);
    blend_factor *= mix(0.2, 1.0, smoothstep(0.0, 2.0, clamp_dist));

    //  [调试] mode 3：R=是否发生夹持，G=anti-flicker 系数。
    if (uDebugMode == 3)
    {
        float clampActive = (any(lessThan(history, nmin)) || any(greaterThan(history, nmax))) ? 1.0 : 0.0;
        float anti = mix(0.2, 1.0, smoothstep(0.0, 2.0, clamp_dist));
        FragColor = vec4(clampActive, anti, 0.0, 1.0);
        return;
    }

    vec3 result = mix(clamped_history, center, blend_factor);
    result = YCbCr_to_RGB(result);

    //  alpha 写本帧混合权重（参考实现如此）。
    FragColor = vec4(result, blend_factor);
}
