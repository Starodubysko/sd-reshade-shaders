// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform float cAmount <
    ui_type = "slider";
    ui_min = -1.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Increases local contrast above 0 and softens fine texture below 0.\nCtrl+Click to enter values beyond -1 or 1.";
> = 0.50;

uniform float cRadius <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Radius";
    ui_tooltip = "Sets the local contrast scale relative to screen height.";
> = 0.50;

uniform float cShadowRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Shadow Rolloff";
    ui_tooltip = "Reduces the effect in shadows.";
> = 0.00;

uniform float cHighlightRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Highlight Rolloff";
    ui_tooltip = "Reduces the effect on bright peaks and HDR highlights.";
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
    #define SD_CLARITY_LEVELS 0
    #define SD_CLARITY_SCALE  4
    #define SD_CLARITY_INT_VAR 0.171875
#elif BUFFER_HEIGHT <= 2700
    #define SD_CLARITY_LEVELS 1
    #define SD_CLARITY_SCALE  8
    #define SD_CLARITY_INT_VAR 0.605469
#else
    #define SD_CLARITY_LEVELS 2
    #define SD_CLARITY_SCALE  16
    #define SD_CLARITY_INT_VAR 0.713867
#endif

#define SD_CLARITY_WORK_W ((BUFFER_WIDTH  + SD_CLARITY_SCALE - 1) / SD_CLARITY_SCALE)
#define SD_CLARITY_WORK_H ((BUFFER_HEIGHT + SD_CLARITY_SCALE - 1) / SD_CLARITY_SCALE)

// Six shiftable Fourier harmonics (sin, cos pairs) packed across three RGBA16F ping-pong targets
texture SD_Clarity_TexA0 < pooled = true; > { Width = SD_CLARITY_WORK_W; Height = SD_CLARITY_WORK_H; Format = RGBA16F; };
texture SD_Clarity_TexA1 < pooled = true; > { Width = SD_CLARITY_WORK_W; Height = SD_CLARITY_WORK_H; Format = RGBA16F; };
texture SD_Clarity_TexA2 < pooled = true; > { Width = SD_CLARITY_WORK_W; Height = SD_CLARITY_WORK_H; Format = RGBA16F; };
texture SD_Clarity_TexB0 < pooled = true; > { Width = SD_CLARITY_WORK_W; Height = SD_CLARITY_WORK_H; Format = RGBA16F; };
texture SD_Clarity_TexB1 < pooled = true; > { Width = SD_CLARITY_WORK_W; Height = SD_CLARITY_WORK_H; Format = RGBA16F; };
texture SD_Clarity_TexB2 < pooled = true; > { Width = SD_CLARITY_WORK_W; Height = SD_CLARITY_WORK_H; Format = RGBA16F; };
sampler sSD_Clarity_A0 { Texture = SD_Clarity_TexA0; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Clarity_A1 { Texture = SD_Clarity_TexA1; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Clarity_A2 { Texture = SD_Clarity_TexA2; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Clarity_B0 { Texture = SD_Clarity_TexB0; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Clarity_B1 { Texture = SD_Clarity_TexB1; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Clarity_B2 { Texture = SD_Clarity_TexB2; AddressU = CLAMP; AddressV = CLAMP; };

#if SD_CLARITY_LEVELS >= 1
texture SD_Clarity_TexD1_0 < pooled = true; > { Width = SD_CLARITY_WORK_W * 2; Height = SD_CLARITY_WORK_H * 2; Format = RGBA16F; };
texture SD_Clarity_TexD1_1 < pooled = true; > { Width = SD_CLARITY_WORK_W * 2; Height = SD_CLARITY_WORK_H * 2; Format = RGBA16F; };
texture SD_Clarity_TexD1_2 < pooled = true; > { Width = SD_CLARITY_WORK_W * 2; Height = SD_CLARITY_WORK_H * 2; Format = RGBA16F; };
sampler sSD_Clarity_D1_0 { Texture = SD_Clarity_TexD1_0; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Clarity_D1_1 { Texture = SD_Clarity_TexD1_1; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Clarity_D1_2 { Texture = SD_Clarity_TexD1_2; AddressU = CLAMP; AddressV = CLAMP; };
#endif
#if SD_CLARITY_LEVELS >= 2
texture SD_Clarity_TexD2_0 < pooled = true; > { Width = SD_CLARITY_WORK_W * 4; Height = SD_CLARITY_WORK_H * 4; Format = RGBA16F; };
texture SD_Clarity_TexD2_1 < pooled = true; > { Width = SD_CLARITY_WORK_W * 4; Height = SD_CLARITY_WORK_H * 4; Format = RGBA16F; };
texture SD_Clarity_TexD2_2 < pooled = true; > { Width = SD_CLARITY_WORK_W * 4; Height = SD_CLARITY_WORK_H * 4; Format = RGBA16F; };
sampler sSD_Clarity_D2_0 { Texture = SD_Clarity_TexD2_0; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Clarity_D2_1 { Texture = SD_Clarity_TexD2_1; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Clarity_D2_2 { Texture = SD_Clarity_TexD2_2; AddressU = CLAMP; AddressV = CLAMP; };
#endif

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

#if BUFFER_COLOR_SPACE != 2
float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }
#endif

// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float SafePow(float x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : 0.0; }

#if !SD_IS_HDR || BUFFER_COLOR_SPACE == 3
float3 SafePow(float3 x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : float3(0.0, 0.0, 0.0); }
#endif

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

// Sign-preserving slope-matched sRGB transfer avoids the IEC shadow slope kink
float LinearToSrgb(float l)
{
    float a = abs(l);
    return (l >= 0.0 ? 1.0 : -1.0) * (a <= 0.003039935
        ? a * 12.9232102
        : 1.055 * SafePow(a, 1.0 / 2.4) - 0.055);
}

#if !SD_IS_HDR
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
#endif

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
#elif BUFFER_COLOR_SPACE == 4 // HLG
    float3 scene = saturate(l * 0.265);
    return scene <= (1.0 / 12.0)
        ? sqrt(3.0 * scene)
        : 0.17883277 * log(max(12.0 * scene - 0.28466892, 1e-7)) + 0.55991073;
#else                         // SDR (sRGB)
    return LinearToSrgb(l);
#endif
}

float WorkLuma(float3 c)
{
#if SD_IS_HDR
    return dot(c, float3(0.2627, 0.6780, 0.0593));
#else
    return dot(c, float3(0.2126, 0.7152, 0.0722));
#endif
}

// Perceptual tone key in [0, 1.35): sRGB diffuse [0, 1] with C1-matched bounded HDR tail above 1
float ComputeKeyTone(float3 lin, out float keyLin)
{
    float3 posLin = max(lin, 0.0);
    float yPos = max(WorkLuma(lin), 0.0);
    keyLin = sqrt(0.5 * dot(posLin, posLin) * (1.0 / 3.0) + 0.5 * yPos * yPos);
    float lo = LinearToSrgb(saturate(keyLin));
    float d = max(keyLin - 1.0, 0.0);
    float hi = 1.0 + (0.15385417 * d) * rcp(0.35 + 0.43958333 * d);
    return (keyLin > 1.0) ? hi : lo;
}

// Evaluate harmonics m = 1..6 via one sincos plus Chebyshev recurrence (omega = pi / 1.45)
void EvalHarmonics(float u, out float4 h0, out float4 h1, out float4 h2)
{
    float s1, c1;
    sincos(2.1666156 * u, s1, c1);
    float s2 = 2.0 * s1 * c1;
    float c2 = 2.0 * c1 * c1 - 1.0;
    float s3 = s2 * c1 + c2 * s1;
    float c3 = c2 * c1 - s2 * s1;
    float s4 = 2.0 * s2 * c2;
    float c4 = 2.0 * c2 * c2 - 1.0;
    float s5 = s4 * c1 + c4 * s1;
    float c5 = c4 * c1 - s4 * s1;
    float s6 = 2.0 * s3 * c3;
    float c6 = 2.0 * c3 * c3 - 1.0;
    h0 = float4(s1, c1, s2, c2);
    h1 = float4(s3, c3, s4, c4);
    h2 = float4(s5, c5, s6, c6);
}

#if SD_CLARITY_LEVELS >= 1
// 13-tap overlapping box filter for 2:1 downsampling across all three harmonic planes
void JimenezDown3(sampler s0, sampler s1, sampler s2, float2 uv, float2 stepUv,
    out float4 o0, out float4 o1, out float4 o2)
{
    static const float3 cTaps[13] = {
        float3( 0.0,  0.0, 0.125),
        float3(-1.0, -1.0, 0.125),  float3( 1.0, -1.0, 0.125),
        float3(-1.0,  1.0, 0.125),  float3( 1.0,  1.0, 0.125),
        float3(-2.0,  0.0, 0.0625), float3( 2.0,  0.0, 0.0625),
        float3( 0.0, -2.0, 0.0625), float3( 0.0,  2.0, 0.0625),
        float3(-2.0, -2.0, 0.03125), float3( 2.0, -2.0, 0.03125),
        float3(-2.0,  2.0, 0.03125), float3( 2.0,  2.0, 0.03125)
    };
    o0 = 0.0;
    o1 = 0.0;
    o2 = 0.0;
    [unroll]
    for (int i = 0; i < 13; ++i)
    {
        float4 p = float4(uv + cTaps[i].xy * stepUv, 0.0, 0.0);
        float w = cTaps[i].z;
        o0 += tex2Dlod(s0, p) * w;
        o1 += tex2Dlod(s1, p) * w;
        o2 += tex2Dlod(s2, p) * w;
    }
}
#endif

// Separable bilinear-paired Gaussian blur sharing weights across all three harmonic planes
void BlurHarmonics(sampler s0, sampler s1, sampler s2, float2 texcoord, float2 axis,
    out float4 o0, out float4 o1, out float4 o2)
{
    // Target sigma spans 0.5% to 3.5% of screen height; subtract prepass and cascade variance
    float targetSigma = (BUFFER_HEIGHT / (float)SD_CLARITY_SCALE) * (0.005 + 0.030 * SanitizeFinite(cRadius, 0.0, 1.0));
    float varG = targetSigma * targetSigma - SD_CLARITY_INT_VAR;

    float4 p0 = float4(texcoord, 0.0, 0.0);
    o0 = tex2Dlod(s0, p0);
    o1 = tex2Dlod(s1, p0);
    o2 = tex2Dlod(s2, p0);
    float wSum = 1.0;

    [branch]
    if (varG > 1e-8)
    {
        float sigma = sqrt(varG);
        float k = -0.5 / varG;
        int n = clamp((int)ceil(3.0 * sigma), 3, 37);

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
                float4 pp = float4(texcoord + offset, 0.0, 0.0);
                float4 pm = float4(texcoord - offset, 0.0, 0.0);

                o0 += (tex2Dlod(s0, pp) + tex2Dlod(s0, pm)) * w;
                o1 += (tex2Dlod(s1, pp) + tex2Dlod(s1, pm)) * w;
                o2 += (tex2Dlod(s2, pp) + tex2Dlod(s2, pm)) * w;
                wSum += 2.0 * w;
            }
        }
    }

    float invW = rcp(wSum);
    o0 *= invW;
    o1 *= invW;
    o2 *= invW;
}

// Push triangle off-screen in NDC to skip helper passes when cAmount is 0 or NaN
void VS_SD_Clarity_RT(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    position = (abs(cAmount) > 0.0) ? position : float4(2.0, 2.0, 0.0, 1.0);
}

// 4x4 native-pixel nonlinear harmonic projection preserves sharp step edges before spatial downsampling
void PS_SD_Clarity_Prepass(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 out0 : SV_Target0, out float4 out1 : SV_Target1, out float4 out2 : SV_Target2)
{
    int2 base = int2(vpos.xy) * 4;
    int2 last = int2(BUFFER_WIDTH, BUFFER_HEIGHT) - 1;
    float4 acc0 = 0.0, acc1 = 0.0, acc2 = 0.0;

    [loop]
    for (int y = 0; y < 4; ++y)
    {
        [loop]
        for (int x = 0; x < 4; ++x)
        {
            float3 lin = ToLinearWork(SanitizeFinite(tex2Dfetch(ReShade::BackBuffer, min(base + int2(x, y), last)).rgb, -65504.0, 65504.0));
            float keyLin;
            float u = ComputeKeyTone(lin, keyLin);
            float4 h0, h1, h2;
            EvalHarmonics(u, h0, h1, h2);
            acc0 += h0;
            acc1 += h1;
            acc2 += h2;
        }
    }

    out0 = acc0 * (1.0 / 16.0);
    out1 = acc1 * (1.0 / 16.0);
    out2 = acc2 * (1.0 / 16.0);
}

#if SD_CLARITY_LEVELS >= 2
void PS_SD_Clarity_Down2(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 out0 : SV_Target0, out float4 out1 : SV_Target1, out float4 out2 : SV_Target2)
{
    JimenezDown3(sSD_Clarity_D2_0, sSD_Clarity_D2_1, sSD_Clarity_D2_2, texcoord,
        1.0 / float2(SD_CLARITY_WORK_W * 4, SD_CLARITY_WORK_H * 4), out0, out1, out2);
}
#endif

#if SD_CLARITY_LEVELS >= 1
void PS_SD_Clarity_Down1(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 out0 : SV_Target0, out float4 out1 : SV_Target1, out float4 out2 : SV_Target2)
{
    JimenezDown3(sSD_Clarity_D1_0, sSD_Clarity_D1_1, sSD_Clarity_D1_2, texcoord,
        1.0 / float2(SD_CLARITY_WORK_W * 2, SD_CLARITY_WORK_H * 2), out0, out1, out2);
}
#endif

void PS_SD_Clarity_BlurH(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 out0 : SV_Target0, out float4 out1 : SV_Target1, out float4 out2 : SV_Target2)
{
    BlurHarmonics(sSD_Clarity_A0, sSD_Clarity_A1, sSD_Clarity_A2, texcoord, float2(1.0 / SD_CLARITY_WORK_W, 0.0), out0, out1, out2);
}

void PS_SD_Clarity_BlurV(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 out0 : SV_Target0, out float4 out1 : SV_Target1, out float4 out2 : SV_Target2)
{
    BlurHarmonics(sSD_Clarity_B0, sSD_Clarity_B1, sSD_Clarity_B2, texcoord, float2(0.0, 1.0 / SD_CLARITY_WORK_H), out0, out1, out2);
}

float4 PS_SD_Clarity(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float rawAmt = SanitizeFinite(cAmount, -65504.0, 65504.0);

    [branch]
    if (rawAmt == 0.0)
        return src;

    float3 lin = ToLinearWork(SanitizeFinite(src.rgb, -65504.0, 65504.0));
    float keyLin;
    float u = ComputeKeyTone(lin, keyLin);

    // Rescale UV because padded cascade targets may exceed BUFFER_WIDTH and BUFFER_HEIGHT
    float2 rtUv = texcoord * (float2(BUFFER_WIDTH, BUFFER_HEIGHT) / ((float)SD_CLARITY_SCALE * float2(SD_CLARITY_WORK_W, SD_CLARITY_WORK_H)));
    float4 pUv = float4(rtUv, 0.0, 0.0);
    float4 b0 = tex2Dlod(sSD_Clarity_A0, pUv);
    float4 b1 = tex2Dlod(sSD_Clarity_A1, pUv);
    float4 b2 = tex2Dlod(sSD_Clarity_A2, pUv);

    float4 h0, h1, h2;
    EvalHarmonics(u, h0, h1, h2);

    // Odd shiftable detail kernel: Cm*sin(m*w*u) - Sm*cos(m*w*u) = G_sigma * sin(m*w*(u(p) - u(q)))
    float detail = 0.025385 * (b0.y * h0.x - b0.x * h0.y)
                 + 0.039936 * (b0.w * h0.z - b0.z * h0.w)
                 + 0.039849 * (b1.y * h1.x - b1.x * h1.y)
                 + 0.029408 * (b1.w * h1.z - b1.z * h1.w)
                 + 0.016297 * (b2.y * h2.x - b2.x * h2.y)
                 + 0.006271 * (b2.w * h2.z - b2.z * h2.w);

    // Smooth cubic-rational coring (0.004^2) keeps 8-bit gradient steps and faint noise from amplifying
    float detail2 = detail * detail;
    detail *= detail2 * rcp(detail2 + 1.6e-5);

    float sr = SanitizeFinite(cShadowRolloff, 0.0, 1.0);
    float hr = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float wTone = (1.0 - sr * (1.0 - smoothstep(0.0, 0.55, u)))
                * (1.0 - hr * smoothstep(0.45, 1.0, u));

    // Smooth C1 HDR taper above reference white preserves bright cloud detail without distorting specular peaks
    float hdrEx = max(keyLin - 1.0, 0.0);
    float wHdr = rcp(1.0 + 0.35 * hdrEx * (hdrEx * rcp(1.0 + hdrEx)));

    // C1-matched overrange saturation at 0: positive boosts cleanly, negative stays strictly below edge-inversion bound
    float absAmt = abs(rawAmt);
    float kEff = (rawAmt > 0.0)
        ? (2.20 * absAmt * rcp(1.0 + 0.375 * absAmt))
        : (-2.20 * absAmt * rcp(1.0 + 1.9130435 * absAmt));

    float rawLog = (2.4 * kEff * detail * wTone * wHdr) * rcp(min(u, 1.0) + 0.22);
    float logGain = rawLog * rsqrt(1.0 + (rawLog * rawLog) * (1.0 / 4.84));
    float gain = exp(logGain);
    float3 outLin = lin * gain;

#if !SD_IS_HDR
    // C2 headroom limiter prevents SDR clipping while passing float values above 1.0 smoothly
    [branch]
    if (logGain > 0.0)
    {
        float cMax = Max3(lin);
        float ceiling = 1.0;
        [branch]
        if (cMax > 1.0)
            ceiling = cMax + (cMax - 1.0) * max(gain - 1.0, 0.0);
        float3 deltaAll = outLin - lin;
        float3 uLim = max(deltaAll, 0.0) * rcp(max(ceiling - lin, 1e-12));
        float uMax = Max3(uLim);
        // U equals uMax times L4(u / uMax) which is at most uMax * 3^(1/4), so uMax at or below 0.5698 cannot exceed 0.75
        [branch]
        if (uMax > 0.5698)
        {
            float3 un = uLim * rcp(max(uMax, 1e-30));
            float3 un2 = un * un;
            float U = uMax * sqrt(sqrt(dot(un2, un2)));
            const float t0 = 0.75;
            if (U > t0)
            {
                float ec = min((U - t0) * (1.0 / (1.0 - t0)), 1e8);
                float gCap = t0 + (1.0 - t0) * (ec * rsqrt(1.0 + ec * ec));
                outLin = lin + (gCap * rcp(max(U, 1e-30))) * deltaAll;
            }
        }
    }
#elif BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4
    // Smooth C1 peak-headroom guard keeps boosted HLG and PQ peaks from hard-clipping without dimming existing peaks
    [branch]
    if (logGain > 0.0)
    {
#if BUFFER_COLOR_SPACE == 3
        float peakLim = 10000.0 / max((float)(SD_REFERENCE_WHITE), 1.0);
#else
        float peakLim = 1.0 / 0.265;
#endif
        float inMax = Max3(lin);
        float lMax = Max3(outLin);
        float knee = max(0.90 * peakLim, inMax);
        if (lMax > knee)
        {
            float span = max(peakLim - knee, 0.0);
            float over = lMax - knee;
            float capped = knee + span * (over * rcp(over + max(span, 1e-30)));
            outLin *= (capped * rcp(max(lMax, 1e-30)));
        }
    }
#endif

    return float4(FromLinearWork(outLin), src.a);
}

technique SD_Clarity <
    ui_label = "SD Clarity";
    ui_tooltip = "Increases or softens local midtone contrast and surface detail while keeping global exposure unchanged.";
>
{
    pass Prepass
    {
        VertexShader = VS_SD_Clarity_RT;
        PixelShader = PS_SD_Clarity_Prepass;
#if SD_CLARITY_LEVELS >= 2
        RenderTarget0 = SD_Clarity_TexD2_0;
        RenderTarget1 = SD_Clarity_TexD2_1;
        RenderTarget2 = SD_Clarity_TexD2_2;
#elif SD_CLARITY_LEVELS == 1
        RenderTarget0 = SD_Clarity_TexD1_0;
        RenderTarget1 = SD_Clarity_TexD1_1;
        RenderTarget2 = SD_Clarity_TexD1_2;
#else
        RenderTarget0 = SD_Clarity_TexA0;
        RenderTarget1 = SD_Clarity_TexA1;
        RenderTarget2 = SD_Clarity_TexA2;
#endif
    }
#if SD_CLARITY_LEVELS >= 2
    pass Down2
    {
        VertexShader = VS_SD_Clarity_RT;
        PixelShader = PS_SD_Clarity_Down2;
        RenderTarget0 = SD_Clarity_TexD1_0;
        RenderTarget1 = SD_Clarity_TexD1_1;
        RenderTarget2 = SD_Clarity_TexD1_2;
    }
#endif
#if SD_CLARITY_LEVELS >= 1
    pass Down1
    {
        VertexShader = VS_SD_Clarity_RT;
        PixelShader = PS_SD_Clarity_Down1;
        RenderTarget0 = SD_Clarity_TexA0;
        RenderTarget1 = SD_Clarity_TexA1;
        RenderTarget2 = SD_Clarity_TexA2;
    }
#endif
    pass BlurH
    {
        VertexShader = VS_SD_Clarity_RT;
        PixelShader = PS_SD_Clarity_BlurH;
        RenderTarget0 = SD_Clarity_TexB0;
        RenderTarget1 = SD_Clarity_TexB1;
        RenderTarget2 = SD_Clarity_TexB2;
    }
    pass BlurV
    {
        VertexShader = VS_SD_Clarity_RT;
        PixelShader = PS_SD_Clarity_BlurV;
        RenderTarget0 = SD_Clarity_TexA0;
        RenderTarget1 = SD_Clarity_TexA1;
        RenderTarget2 = SD_Clarity_TexA2;
    }
    pass Apply
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Clarity;
    }
}
