// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform float cAmount <
    ui_type = "slider";
    ui_min = -1.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Darkens shadows above 0 and lifts them below 0.\nCtrl+Click to enter values beyond -1 or 1.";
> = 0.50;

uniform float cRange <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Range";
    ui_tooltip = "Sets how far the effect extends from deep shadows toward midtones.";
> = 0.50;

uniform float cBlackPoint <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Black Point";
    ui_tooltip = "Lowers washed-out black levels to zero. High values clip near-black detail.\nCtrl+Click to enter values greater than 1.";
> = 0.00;

uniform float cTechnique <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Channel Mix";
    ui_tooltip = "0 keeps original saturation.\n1 scales RGB channels separately, increasing shadow saturation when darkening and softening it when lifting.";
> = 0.00;

#define SD_IS_HDR (BUFFER_COLOR_SPACE == 2 || BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4)

// Target nits for scRGB and HDR10 (ITU-R BT.2408 default)
#if BUFFER_COLOR_SPACE == 2 || BUFFER_COLOR_SPACE == 3
    #if !defined(SD_REFERENCE_WHITE)
        #define SD_REFERENCE_WHITE 203.0
    #endif
#endif

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }

// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float SafePow(float x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : 0.0; }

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

// Sign-preserving slope-matched sRGB transfer avoids the IEC 0.04045 shadow slope kink
float SrgbToLinear(float v)
{
    float a = abs(v);
    return (v >= 0.0 ? 1.0 : -1.0) * (a <= 0.039285714
        ? a * (1.0 / 12.9232102)
        : SafePow((a + 0.055) / 1.055, 2.4));
}

#if !SD_IS_HDR
float3 SrgbToLinear(float3 v)
{
    float3 a = abs(v);
    return (v >= 0.0 ? float3(1.0, 1.0, 1.0) : float3(-1.0, -1.0, -1.0)) * (a <= 0.039285714
        ? a * (1.0 / 12.9232102)
        : SafePow((a + 0.055) / 1.055, 2.4));
}
#endif

#if SD_IS_HDR
float LinearToSrgb(float l)
{
    float a = abs(l);
    return (l >= 0.0 ? 1.0 : -1.0) * (a <= 0.003039935
        ? a * 12.9232102
        : 1.055 * SafePow(a, 1.0 / 2.4) - 0.055);
}
#endif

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

// Quintic weight: 1 at signal 0, 0 at ceiling p with zero first and second derivatives
float Weight(float s, float p, float rcpP)
{
    float u = saturate((p - s) * rcpP);
    return (u * u * u) * (u * (6.0 * u - 15.0) + 10.0);
}

float3 Weight(float3 s, float p, float rcpP)
{
    float3 u = saturate((p - s) * rcpP);
    return (u * u * u) * (u * (6.0 * u - 15.0) + 10.0);
}

float4 PS_SD_Umbra(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float amt = SanitizeFinite(cAmount, -65504.0, 65504.0);
    float bp = SanitizeFinite(cBlackPoint, 0.0, 65504.0);

    [branch]
    if (amt == 0.0 && bp <= 0.0)
        return src;

    float3 safeRgb = SanitizeFinite(src.rgb, -65504.0, 65504.0);
    float p = 0.20 + 0.50 * SanitizeFinite(cRange, 0.0, 1.0);

    // Gate on the dominant channel so bright primaries never pass as shadows
#if SD_IS_HDR
    float pLin = SrgbToLinear(p);
    // PQ and HLG encode native BT.2020 monotonically so encoded Max3 matches linear Max3
#if BUFFER_COLOR_SPACE == 3
    float btRaw = pLin * (max((float)(SD_REFERENCE_WHITE), 1.0) / 10000.0);
    if (btRaw < 1.0)
    {
        float yThr = SafePow(btRaw, 0.1593017578125);
        float pEnc = (btRaw > 0.0) ? SafePow((0.8359375 + 18.8515625 * yThr) / (1.0 + 18.6875 * yThr), 78.84375) : 0.0;
        [branch]
        if (Max3(safeRgb) >= pEnc)
            return float4(safeRgb, src.a);
    }
#elif BUFFER_COLOR_SPACE == 4
    float scThr = saturate(pLin * 0.265);
    float pEnc = (scThr <= (1.0 / 12.0))
        ? sqrt(3.0 * scThr)
        : 0.17883277 * log(max(12.0 * scThr - 0.28466892, 1e-7)) + 0.55991073;
    [branch]
    if (Max3(safeRgb) >= pEnc)
        return float4(safeRgb, src.a);
#endif
    float3 lin = ToLinearWork(safeRgb);
    float cMax = Max3(lin);

    [branch]
    if (cMax >= pLin)
        return float4(safeRgb, src.a);

    float cPos = max(cMax, 0.0);
    float sPos = LinearToSrgb(cPos);
#else
    float sMax = Max3(safeRgb);

    [branch]
    if (sMax >= p)
        return float4(safeRgb, src.a);

    float3 lin = ToLinearWork(safeRgb);
    float cPos = max(Max3(lin), 0.0);
    float sPos = max(sMax, 0.0);
#endif

    // C1-matched linear-light gain: positive Amount darkens toward 1 - k, negative Amount lifts toward 1 + 2 while staying strictly monotonic
    float rcpP = rcp(p);
    float k = (amt >= 0.0)
        ? ((2.5 * amt) * rcp(1.0 + 2.5 * amt))
        : ((2.5 * amt) * rcp(1.0 - 1.25 * amt));
    float w = Weight(sPos, p, rcpP);

    float beta = 0.0;
    float gain = 1.0 - k * w;
    [branch]
    if (bp > 0.0)
    {
        float bMax = 0.5 * p;
        float bKnee = 0.70 * bMax;
        float bRaw = bp * 0.08;
        float bOver = max(bRaw - bKnee, 0.0);
        float b = (bRaw <= bKnee) ? bRaw : (bKnee + (bMax - bKnee) * (bOver * rcp(bOver + (bMax - bKnee))));
        beta = SrgbToLinear(b) * (rcp(Weight(b, p, rcpP)) - k);
        gain = max(gain - beta * rcp(max(cPos, 1e-12)) * w, 0.0);
    }

    float3 outLin = lin * gain;

    float techMix = SanitizeFinite(cTechnique, 0.0, 1.0);

    [branch]
    if (techMix > 0.0)
    {
#if SD_IS_HDR
        float3 sig = LinearToSrgb(max(lin, 0.0));
#else
        float3 sig = max(safeRgb, 0.0);
#endif
        float3 wc = Weight(sig, p, rcpP);
        float uPos = saturate((p - sPos) * rcpP);
        float3 wcUse = (amt < 0.0) ? lerp(w, wc, uPos * uPos) : wc;

        // Negative wide-gamut channels follow the uniform gain
        float3 rgbLin = max(max(lin, 0.0) * (1.0 - k * wcUse) - beta * wcUse, 0.0) + min(lin, 0.0) * gain;

        // Fade darkening to uniform gain across the upper half of p; lift already fades C1 via uPos squared
        float t = saturate((p - sPos) * rcpP * 2.0);
        float mixW = (amt < 0.0) ? techMix : (techMix * t * t * (3.0 - 2.0 * t));
        outLin = lerp(outLin, rgbLin, mixW);
    }

    return float4(FromLinearWork(outLin), src.a);
}

technique SD_Umbra <
    ui_label = "SD Umbra";
    ui_tooltip = "Darkens or lifts shadows and lowers washed-out black levels while keeping midtones and highlights unchanged.";
>
{
    pass
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Umbra;
    }
}
