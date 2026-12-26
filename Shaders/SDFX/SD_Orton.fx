// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform int cTechnique <
    ui_type = "combo";
    ui_items = "Classic\0Sharp\0";
    ui_label = "Technique";
    ui_tooltip = "Classic overexposes the sharp image, softening fine detail into the glow.\nSharp overexposes only the blurred copy to keep fine detail crisp.";
> = 0;

uniform float cAmount <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Sets glow and contrast strength.";
> = 0.50;

uniform float cRadius <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Radius";
    ui_tooltip = "Sets the glow spread relative to screen height.";
> = 0.50;

uniform float cHighlightRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Highlight Rolloff";
    ui_tooltip = "Reduces glow and darkening on bright surfaces and HDR highlights.";
> = 0.00;

uniform float cShadowRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Shadow Rolloff";
    ui_tooltip = "Reduces shadow darkening while keeping pure black untouched.";
> = 0.00;

#define SD_IS_HDR (BUFFER_COLOR_SPACE == 2 || BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4)

// Target nits for scRGB and HDR10 (ITU-R BT.2408 default)
#if BUFFER_COLOR_SPACE == 2 || BUFFER_COLOR_SPACE == 3
    #if !defined(SD_REFERENCE_WHITE)
        #define SD_REFERENCE_WHITE 203.0
    #endif
#endif

// Normalize working blur height to 338 or below so separable Gaussian taps stay O(1) across 1080p to 8K
#if BUFFER_HEIGHT <= 1350
    #define SD_ORTON_LEVELS 0
    #define SD_ORTON_SCALE  4
    #define SD_ORTON_INT_VAR 0.171875
#elif BUFFER_HEIGHT <= 2700
    #define SD_ORTON_LEVELS 1
    #define SD_ORTON_SCALE  8
    #define SD_ORTON_INT_VAR 0.605469
#else
    #define SD_ORTON_LEVELS 2
    #define SD_ORTON_SCALE  16
    #define SD_ORTON_INT_VAR 0.713867
#endif

#define SD_ORTON_WORK_W ((BUFFER_WIDTH  + SD_ORTON_SCALE - 1) / SD_ORTON_SCALE)
#define SD_ORTON_WORK_H ((BUFFER_HEIGHT + SD_ORTON_SCALE - 1) / SD_ORTON_SCALE)

texture SD_Orton_TexA < pooled = true; > { Width = SD_ORTON_WORK_W; Height = SD_ORTON_WORK_H; Format = RGBA16F; };
texture SD_Orton_TexB < pooled = true; > { Width = SD_ORTON_WORK_W; Height = SD_ORTON_WORK_H; Format = RGBA16F; };
sampler sSD_Orton_A { Texture = SD_Orton_TexA; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Orton_B { Texture = SD_Orton_TexB; AddressU = CLAMP; AddressV = CLAMP; };

#if SD_ORTON_LEVELS >= 1
texture SD_Orton_TexD1 < pooled = true; > { Width = SD_ORTON_WORK_W * 2; Height = SD_ORTON_WORK_H * 2; Format = RGBA16F; };
sampler sSD_Orton_D1 { Texture = SD_Orton_TexD1; AddressU = CLAMP; AddressV = CLAMP; };
#endif
#if SD_ORTON_LEVELS >= 2
texture SD_Orton_TexD2 < pooled = true; > { Width = SD_ORTON_WORK_W * 4; Height = SD_ORTON_WORK_H * 4; Format = RGBA16F; };
sampler sSD_Orton_D2 { Texture = SD_Orton_TexD2; AddressU = CLAMP; AddressV = CLAMP; };
#endif

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }

// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float3 SafePow(float3 x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : float3(0.0, 0.0, 0.0); }

#if BUFFER_COLOR_SPACE == 2
// ITU-R BT.709 and BT.2020 matrices (D65 white point)
float3 Bt709ToBt2020(float3 c)
{
    return float3(dot(c, float3(0.6274039, 0.3292830, 0.0433131)),
                  dot(c, float3(0.0690973, 0.9195404, 0.0113623)),
                  dot(c, float3(0.0163914, 0.0880133, 0.8955953)));
}

float3 Bt2020ToBt709(float3 c)
{
    return float3(dot(c, float3( 1.6604910, -0.5876411, -0.0728499)),
                  dot(c, float3(-0.1245505,  1.1328999, -0.0083494)),
                  dot(c, float3(-0.0181508, -0.1005789,  1.1187297)));
}
#endif

// Sign-preserving slope-matched sRGB transfer, extended above 1 for HDR
float3 SrgbToLinear(float3 v)
{
    float3 a = abs(v);
    return (v >= 0.0 ? float3(1.0, 1.0, 1.0) : float3(-1.0, -1.0, -1.0)) * (a <= 0.039285714
        ? a * (1.0 / 12.9232102)
        : SafePow((a + 0.055) / 1.055, 2.4));
}

float3 LinearToSrgb(float3 l)
{
    float3 a = abs(l);
    return (l >= 0.0 ? float3(1.0, 1.0, 1.0) : float3(-1.0, -1.0, -1.0)) * (a <= 0.003039935
        ? a * 12.9232102
        : 1.055 * SafePow(a, 1.0 / 2.4) - 0.055);
}

// Linear working light normalized to reference white: BT.709 in SDR, BT.2020 in HDR
float3 ToLinearWork(float3 c)
{
#if BUFFER_COLOR_SPACE == 2   // scRGB
    return Bt709ToBt2020(c * (80.0 / max((float)(SD_REFERENCE_WHITE), 1.0)));
#elif BUFFER_COLOR_SPACE == 3 // HDR10 (PQ)
    float3 p = SafePow(saturate(c), 1.0 / 78.84375);
    float3 lin = SafePow(max(p - 0.8359375, 0.0) / max(18.8515625 - 18.6875 * p, 1e-6), 1.0 / 0.1593017578125);
    return lin * (10000.0 / max((float)(SD_REFERENCE_WHITE), 1.0));
#elif BUFFER_COLOR_SPACE == 4 // HLG (0.265 scene light matches BT.2408 reference white)
    float3 e = saturate(c);
    float3 scene = e <= 0.5
        ? e * e * (1.0 / 3.0)
        : (exp((e - 0.55991073) / 0.17883277) + 0.28466892) * (1.0 / 12.0);
    return scene * (1.0 / 0.265);
#else                         // SDR (sRGB)
    return SrgbToLinear(c);
#endif
}

#if SD_IS_HDR
float3 FromLinearWork(float3 l)
{
#if BUFFER_COLOR_SPACE == 2   // scRGB
    return SanitizeFinite(Bt2020ToBt709(l) * (max((float)(SD_REFERENCE_WHITE), 1.0) / 80.0), -65504.0, 65504.0);
#elif BUFFER_COLOR_SPACE == 3 // HDR10 (PQ)
    float3 bt2020 = saturate(l * (max((float)(SD_REFERENCE_WHITE), 1.0) / 10000.0));
    float3 y = SafePow(bt2020, 0.1593017578125);
    float3 pq = SafePow((0.8359375 + 18.8515625 * y) / (1.0 + 18.6875 * y), 78.84375);
    // Keep zero exact instead of returning the PQ offset floor
    return bt2020 > 0.0 ? pq : float3(0.0, 0.0, 0.0);
#else                         // HLG
    float3 scene = saturate(l * 0.265);
    return scene <= (1.0 / 12.0)
        ? sqrt(3.0 * scene)
        : 0.17883277 * log(max(12.0 * scene - 0.28466892, 1e-7)) + 0.55991073;
#endif
}
#endif

// Screen blend with itself, clamped at reference white
float3 Screen(float3 v)
{
    float3 s = saturate(v);
    return s * (2.0 - s);
}

#if SD_ORTON_LEVELS >= 1
// 13-tap overlapping box filter for 2:1 downsampling without firefly shimmer
float3 JimenezDown(sampler s, float2 uv, float2 stepUv)
{
    float2 d1 = stepUv;
    float2 d2 = stepUv * 2.0;

    float3 sum = tex2Dlod(s, float4(uv, 0.0, 0.0)).rgb * 0.125;
    sum += (tex2Dlod(s, float4(uv + float2(-d1.x, -d1.y), 0.0, 0.0)).rgb
          + tex2Dlod(s, float4(uv + float2( d1.x, -d1.y), 0.0, 0.0)).rgb
          + tex2Dlod(s, float4(uv + float2(-d1.x,  d1.y), 0.0, 0.0)).rgb
          + tex2Dlod(s, float4(uv + float2( d1.x,  d1.y), 0.0, 0.0)).rgb) * 0.125;
    sum += (tex2Dlod(s, float4(uv + float2(-d2.x,  0.0),  0.0, 0.0)).rgb
          + tex2Dlod(s, float4(uv + float2( d2.x,  0.0),  0.0, 0.0)).rgb
          + tex2Dlod(s, float4(uv + float2( 0.0,  -d2.y), 0.0, 0.0)).rgb
          + tex2Dlod(s, float4(uv + float2( 0.0,   d2.y), 0.0, 0.0)).rgb) * 0.0625;
    sum += (tex2Dlod(s, float4(uv + float2(-d2.x, -d2.y), 0.0, 0.0)).rgb
          + tex2Dlod(s, float4(uv + float2( d2.x, -d2.y), 0.0, 0.0)).rgb
          + tex2Dlod(s, float4(uv + float2(-d2.x,  d2.y), 0.0, 0.0)).rgb
          + tex2Dlod(s, float4(uv + float2( d2.x,  d2.y), 0.0, 0.0)).rgb) * 0.03125;
    return sum;
}
#endif

float3 Blur(sampler s, float2 texcoord, float2 axis)
{
    // Target sigma spans 0.5% to 3.5% of screen height; subtract prepass and cascade variance
    float targetSigma = (BUFFER_HEIGHT / (float)SD_ORTON_SCALE) * (0.005 + 0.030 * SanitizeFinite(cRadius, 0.0, 1.0));
    float varG = targetSigma * targetSigma - SD_ORTON_INT_VAR;

    float3 sum = tex2Dlod(s, float4(texcoord, 0.0, 0.0)).rgb;
    float wSum = 1.0;

    [branch]
    if (varG > 1e-8)
    {
        float sigma = sqrt(varG);
        float k = -0.5 / varG;
        int n = clamp((int)ceil(3.0 * sigma), 3, 37);

        // Paired taps use bilinear filtering to fetch two weights at once
        [loop]
        for (int i = 1; i <= n; i += 2)
        {
            float e0 = k * (i * i);
            float e1 = k * ((i + 1) * (i + 1));
            float w0 = (e0 > -18.0) ? exp(e0) : 0.0;
            float w1 = (e1 > -18.0) ? exp(e1) : 0.0;
            float w = w0 + w1;
            if (w > 1e-7)
            {
                float2 offset = axis * ((i * w0 + (i + 1) * w1) / w);

                sum += (tex2Dlod(s, float4(texcoord + offset, 0.0, 0.0)).rgb
                      + tex2Dlod(s, float4(texcoord - offset, 0.0, 0.0)).rgb) * w;
                wSum += 2.0 * w;
            }
        }
    }

    return sum * rcp(wSum);
}

// Positive ternary forces FXC strict lt so zero, negative and NaN cAmount all cull helper passes
void VS_SD_Orton_RT(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    position = (cAmount > 0.0) ? position : float4(2.0, 2.0, 0.0, 1.0);
}

// 4x4 box downsample in linear light; clamp negatives and compress HDR peaks before blurring
float4 PS_SD_Orton_Prepass(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    int2 base = int2(vpos.xy) * 4;
    int2 last = int2(BUFFER_WIDTH, BUFFER_HEIGHT) - 1;
    float3 sum = 0.0;

    [unroll]
    for (int y = 0; y < 4; y++)
    {
        [unroll]
        for (int x = 0; x < 4; x++)
        {
            float3 c = max(ToLinearWork(SanitizeFinite(tex2Dfetch(ReShade::BackBuffer, min(base + int2(x, y), last)).rgb, -65504.0, 65504.0)), 0.0);
            sum += min(c, 1.0) + (1.0 - rcp(max(c, 1.0)));
        }
    }

    return float4(sum * (1.0 / 16.0), 1.0);
}

#if SD_ORTON_LEVELS >= 2
float4 PS_SD_Orton_Down2(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    return float4(JimenezDown(sSD_Orton_D2, texcoord, 1.0 / float2(SD_ORTON_WORK_W * 4, SD_ORTON_WORK_H * 4)), 1.0);
}
#endif

#if SD_ORTON_LEVELS >= 1
float4 PS_SD_Orton_Down1(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    return float4(JimenezDown(sSD_Orton_D1, texcoord, 1.0 / float2(SD_ORTON_WORK_W * 2, SD_ORTON_WORK_H * 2)), 1.0);
}
#endif

float4 PS_SD_Orton_BlurH(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    return float4(Blur(sSD_Orton_A, texcoord, float2(1.0 / SD_ORTON_WORK_W, 0.0)), 1.0);
}

float4 PS_SD_Orton_BlurV(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    return float4(Blur(sSD_Orton_B, texcoord, float2(0.0, 1.0 / SD_ORTON_WORK_H)), 1.0);
}

float4 PS_SD_Orton(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float amt = SanitizeFinite(cAmount, 0.0, 1.0);

    [branch]
    if (amt <= 0.0)
        return src;

#if SD_IS_HDR
    float3 vLin = ToLinearWork(SanitizeFinite(src.rgb, -65504.0, 65504.0));
    float3 v = LinearToSrgb(vLin);
#else
    float3 v = SanitizeFinite(src.rgb, -65504.0, 65504.0);
#endif

    // Rescale UV because padded cascade targets may exceed BUFFER_WIDTH and BUFFER_HEIGHT
    float2 rtUv = texcoord * (float2(BUFFER_WIDTH, BUFFER_HEIGHT) / ((float)SD_ORTON_SCALE * float2(SD_ORTON_WORK_W, SD_ORTON_WORK_H)));
    float3 blurred = Screen(LinearToSrgb(saturate(tex2Dlod(sSD_Orton_A, float4(rtUv, 0.0, 0.0)).rgb)));

    // Sharp overexposes local blur to keep detail contrast; 3 - 2t keeps C1 continuity at 1
    float3 gain;
    if (cTechnique > 0)
    {
        gain = blurred * (3.0 - 2.0 * blurred);
        float3 vSat = saturate(v);
        gain -= max(gain - 1.0, 0.0) * (vSat * vSat);
    }
    else
    {
        gain = blurred * (3.0 - 2.0 * Screen(v));
    }

    float hr = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float sr = SanitizeFinite(cShadowRolloff, 0.0, 1.0);
    float effAmt = amt;
    [branch]
    if (hr > 0.0 || sr > 0.0)
    {
        float vMax = max(Max3(v), 0.0);
        if (sr > 0.0)
            gain += max(1.0 - gain, 0.0) * (sr * (1.0 - smoothstep(0.0, 0.55, vMax)));
        if (hr > 0.0)
        {
#if SD_IS_HDR
            float over = max(vMax - 1.0, 0.0);
            effAmt *= (1.0 - hr * smoothstep(0.55, 1.35, vMax)) * rcp(1.0 + 2.0 * hr * over * over);
#else
            effAmt *= 1.0 - hr * smoothstep(0.45, 1.0, vMax);
#endif
        }
    }

#if SD_IS_HDR
    // Smooth positive-sum gain avoids channel-crossing jumps while keeping BT.2020 primaries in gamut
    float3 outPosLin = SrgbToLinear(max(v, 0.0) * lerp(float3(1.0, 1.0, 1.0), gain, effAmt));
    float3 posLin = max(vLin, 0.0);
    float posSum = posLin.r + posLin.g + posLin.b;
    float linGain = (posSum > 1e-30) ? (outPosLin.r + outPosLin.g + outPosLin.b) * rcp(max(posSum, 1e-30)) : 1.0;
    return float4(FromLinearWork(outPosLin + min(vLin, 0.0) * linGain), src.a);
#else
    return float4(v * lerp(float3(1.0, 1.0, 1.0), gain, effAmt), src.a);
#endif
}

technique SD_Orton <
    ui_label = "SD Orton";
    ui_tooltip = "Blends the image with an overexposed out-of-focus copy for a soft glow and deep shadows.";
>
{
    pass Prepass
    {
        VertexShader = VS_SD_Orton_RT;
        PixelShader = PS_SD_Orton_Prepass;
#if SD_ORTON_LEVELS >= 2
        RenderTarget = SD_Orton_TexD2;
#elif SD_ORTON_LEVELS == 1
        RenderTarget = SD_Orton_TexD1;
#else
        RenderTarget = SD_Orton_TexA;
#endif
    }
#if SD_ORTON_LEVELS >= 2
    pass Down2
    {
        VertexShader = VS_SD_Orton_RT;
        PixelShader = PS_SD_Orton_Down2;
        RenderTarget = SD_Orton_TexD1;
    }
#endif
#if SD_ORTON_LEVELS >= 1
    pass Down1
    {
        VertexShader = VS_SD_Orton_RT;
        PixelShader = PS_SD_Orton_Down1;
        RenderTarget = SD_Orton_TexA;
    }
#endif
    pass BlurH
    {
        VertexShader = VS_SD_Orton_RT;
        PixelShader = PS_SD_Orton_BlurH;
        RenderTarget = SD_Orton_TexB;
    }
    pass BlurV
    {
        VertexShader = VS_SD_Orton_RT;
        PixelShader = PS_SD_Orton_BlurV;
        RenderTarget = SD_Orton_TexA;
    }
    pass Composite
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Orton;
    }
}
