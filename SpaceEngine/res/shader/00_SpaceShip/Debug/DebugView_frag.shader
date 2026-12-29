#version 330 core

in vec2 TexCoords;
out vec4 FragColor;

uniform sampler2D uTex;
uniform int uMode;
uniform float uScale;
uniform float uExposure;

vec3 Tonemap(vec3 c)
{
return 1.0 - exp(-c * uExposure);
}

void main()
{
	vec4 c = texture(uTex, TexCoords);
	vec3 color = vec3(0.0);

	switch (uMode)
	{
		case 1:  // HDR (post-TAA)
            color = Tonemap(c.rgb);
            break;
        case 2:  // GPosition
            color = clamp(c.rgb * uScale, 0.0, 1.0);
            break;
        case 3:  // GNormal: raw world normal in [-1, 1]
            color = c.rgb * 0.5 + 0.5;
            break;
        case 4:  // GAlbedo
            color = c.rgb;
            break;
        case 5:  // GPBR: r=roughness, g=ao, b=subpixel coverage, a=emission
            color = c.rgb;
            break;
        case 6:  // Depth
            color = vec3(c.r);
            break;
        case 7:  // SSAO
            color = vec3(c.r);
            break;
        case 8:  // SSAOBlur
            color = vec3(c.r);
            break;
        case 9:  // BloomMip
            color = Tonemap(c.rgb);
            break;
        case 10: // TAA Velocity: xy=UV delta, a=validity
            color = vec3(abs(c.r) * uScale, abs(c.g) * uScale, c.a);
            break;
        case 11: // TAA History
            color = Tonemap(c.rgb);
            break;
        default:
            color = c.rgb;
            break;
	}

    FragColor = vec4(clamp(color, 0.0, 1.0), 1.0);
}