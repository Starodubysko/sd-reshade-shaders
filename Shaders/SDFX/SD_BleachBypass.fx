// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform int cTechnique <
    ui_type = "combo";
    ui_items = "Subtle\0Balanced\0Intense\0Color\0";
    ui_label = "Technique";
    ui_tooltip = "Subtle protects amber and skin tones, mutes green and cyan hues and gently deepens shadows.\nBalanced deepens shadows and lower midtones with uniform desaturation and color darkening.\nIntense combines deep shadows, lifted upper midtones and strong desaturation.\nColor skips neutral contrast and applies protected desaturation, color darkening and Tone.";
> = 0;

uniform float cAmount <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Sets contrast and desaturation strength.\nCtrl+Click to enter values greater than 1.";
> = 0.50;

uniform int cTone <
    ui_type = "combo";
    ui_items = "Neutral\0Cool\0Warm\0Emerald\0";
    ui_label = "Tone";
    ui_tooltip = "Tints shadows and midtones while keeping pure black and reference white neutral.";
> = 0;

uniform float cToneAmount <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Tone Amount";
    ui_tooltip = "Sets tint strength independently of Amount.\nCtrl+Click to enter values greater than 1.";
> = 0.50;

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
float Min3(float3 c) { return min(c.r, min(c.g, c.b)); }

// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float SafePow(float x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : 0.0; }

#if !SD_IS_HDR || BUFFER_COLOR_SPACE == 3
float3 SafePow(float3 x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : float3(0.0, 0.0, 0.0); }
#endif

#if BUFFER_COLOR_SPACE == 2
// ITU-R BT.709 and BT.2020 conversions (D65 white point)
float3 Bt709ToBt2020(float3 c)
{
    return float3(dot(c, float3(0.6274039, 0.3292830, 0.0433131)),
                  dot(c, float3(0.0690973, 0.9195404, 0.0113623)),
                  dot(c, float3(0.0163914, 0.0880133, 0.8955953)));
}
#endif

#if SD_IS_HDR
float3 Bt2020ToBt709(float3 c)
{
    return float3(dot(c, float3( 1.6604910, -0.5876411, -0.0728499)),
                  dot(c, float3(-0.1245505,  1.1328999, -0.0083494)),
                  dot(c, float3(-0.0181508, -0.1005789,  1.1187297)));
}
#endif

// Sign-preserving slope-matched sRGB constants avoid the IEC shadow slope kink
float SrgbToLinear(float v)
{
    float a = abs(v);
    return (v >= 0.0 ? 1.0 : -1.0) * (a <= 0.039285714
        ? a * (1.0 / 12.9232102)
        : SafePow((a + 0.055) / 1.055, 2.4));
}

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

float3 ToBt709(float3 c)
{
#if SD_IS_HDR
    return Bt2020ToBt709(c);
#else
    return c;
#endif
}

// Panchromatic silver weights (boosted red and blue vs Rec.709, transformed into BT.2020 in HDR)
float SilverLuma(float3 c)
{
#if SD_IS_HDR
    return dot(c, float3(0.422253, 0.390979, 0.186768));
#else
    return dot(c, float3(0.295000, 0.515000, 0.190000));
#endif
}

float EvalTail(float y, float m1, float k)
{
    float x = y - 1.0;
    return y + (m1 - 1.0) * (x / (1.0 + k * x));
}

// Analytical zero-limit slope keeps dim shadows positive and continuous below the key floor
float SlopeZero(float effAmt, int tech)
{
    return (tech == 0) ? (1.0 - effAmt * 0.44) : rcp(1.0 + ((tech == 1) ? 1.55 : 2.65) * effAmt);
}

float TailSlope(float effAmt, int tech)
{
    return (tech == 0) ? (1.0 - effAmt * 0.44) : (1.0 - ((tech == 1) ? 0.50 : 0.60) * effAmt);
}

float EvalCurve(float y, float effAmt, int tech)
{
    float res = 0.0;
    [branch]
    if (y > 1.0)
    {
        res = EvalTail(y, TailSlope(effAmt, tech), 0.75);
    }
    else
    {
        float s = LinearToSrgb(y);
        float u = 1.0 - s;
        float sOut;

        [branch]
        if (tech == 0) // Subtle: protective toe slope with gentle upper-mid contrast
        {
            float k = 1.0 + 0.85 * effAmt;
            float sp = SafePow(s, k);
            float qp = SafePow(u * (0.52 / 0.48), k);
            float sumP = sp + qp;
            float sc = (sumP > 0.0) ? (sp / max(sumP, 1e-30)) : 0.0;
            sOut = lerp(s, sc, effAmt * 0.44);
        }
        else [branch] if (tech == 1) // Balanced: rational toe darkening with mild upper-mid slope reduction
        {
            float B = 0.50 * effAmt;
            float D = 1.55 * effAmt;
            sOut = s * (1.0 + B * s * u) / (1.0 + D * u * u);
        }
        else // Intense: deep shadow toe and upper-mid boost with highlight slope flattening
        {
            float B = 0.60 * effAmt;
            float D = 2.65 * effAmt;
            float M = 2.15 * effAmt;
            float denom = 1.0 + D * (0.50 * u * u + 0.50 * u * u * u);
            sOut = s * (1.0 + B * s * u + M * s * s * u * u) / denom;
        }

        res = SrgbToLinear(sOut);
    }
    return res;
}

float Overdrive(float x)
{
    float d = max(x - 1.0, 0.0);
    return (x <= 1.0) ? x : (1.0 + 0.40 * (d / (d + 0.40)));
}

float3 ApplyToneCast(float3 cWork, float yWork, float effTone, int toneMode)
{
    float3 res = cWork;
    if (yWork > 0.0 && yWork < 1.0)
    {
        float s = LinearToSrgb(yWork);
        float3 shadowTint;
        float3 midTint;
        float shExp = 1.65;
        float wMidScale = 0.70;
        float wShScale = 0.92;

        // Luminance-normalized shadow and midtone multipliers (pre-baked in BT.2020 for HDR)
        if (toneMode == 1) // Cool: steel cobalt-cyan tint
        {
#if SD_IS_HDR
            shadowTint = float3(0.89042, 1.00638, 1.41226);
            midTint    = float3(0.96669, 1.00217, 1.12268);
#else
            shadowTint = float3(0.78427, 1.01743, 1.46256);
            midTint    = float3(0.93448, 1.00558, 1.13763);
#endif
        }
        else if (toneMode == 2) // Warm: selenium-amber tint
        {
#if SD_IS_HDR
            shadowTint = float3(1.11561, 0.98619, 0.64595);
            midTint    = float3(1.03697, 0.99706, 0.86993);
#else
            shadowTint = float3(1.22587, 0.97291, 0.60321);
            midTint    = float3(1.07260, 0.99315, 0.85411);
#endif
        }
        else // Emerald: cyan-green shadow tint (all modes taper to 1.0 at reference white and above)
        {
#if SD_IS_HDR
            shadowTint = float3(0.79870, 1.07569, 1.02604);
            midTint    = float3(1.00018, 1.01038, 0.88049);
#else
            shadowTint = float3(0.61937, 1.11060, 1.02517);
            midTint    = float3(1.00291, 1.01274, 0.86525);
#endif
            shExp = 2.10;
            wMidScale = 0.65;
            wShScale = 0.90;
        }

        float u = 1.0 - s;
        float wSh = SafePow(u, shExp);
        float wMid = 4.0 * s * u * u;
        float3 combined = lerp(float3(1.0, 1.0, 1.0), midTint, saturate(wMid * wMidScale));
        combined = lerp(combined, shadowTint, saturate(wSh * wShScale));
        res = cWork * lerp(float3(1.0, 1.0, 1.0), combined, effTone);
    }
    return res;
}

// Smooth C1 cap above 0.86 prevents overdrive desaturation from hard-clipping at 1.0
float SoftCap86(float x)
{
    float d = max(x - 0.86, 0.0);
    return (x <= 0.86) ? x : (0.86 + 0.14 * (d / (d + 0.14)));
}

float4 PS_SD_BleachBypass(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float rawAmt = SanitizeFinite(cAmount, 0.0, 65504.0);
    int toneMode = clamp(cTone, 0, 3);
    float rawToneAmt = SanitizeFinite(cToneAmount, 0.0, 65504.0);
    float effTone = (toneMode != 0 && rawToneAmt > 0.0) ? Overdrive(rawToneAmt) : 0.0;

    [branch]
    if (rawAmt <= 0.0 && effTone <= 0.0)
        return src;

    int tech = clamp(cTechnique, 0, 3);
    float effAmt = Overdrive(rawAmt);

    float3 workLin = ToLinearWork(SanitizeFinite(src.rgb, -65504.0, 65504.0));
    float3 pos = max(workLin, 0.0);
    float3 neg = workLin - pos;

    float gain = 1.0;
    float desat = 0.0;
    float3 outWork = pos;

    [branch]
    if (rawAmt > 0.0)
    {
        // Shared BT.709 key norm and saturation keep SDR and HDR response matched
        float3 pos709 = ToBt709(pos);
        float yPos = WorkLuma(pos);

        [branch]
        if (tech != 3)
        {
            float key = sqrt(0.5 * dot(pos709, pos709) * (1.0 / 3.0) + 0.5 * yPos * yPos);
            [branch]
            if (key > 1e-12)
                gain = EvalCurve(key, effAmt, tech) / max(key, 1e-12);
            else
                gain = SlopeZero(effAmt, tech);
        }

        float3 contrasted = pos * gain;
        float3 c709 = max(pos709 * gain, 0.0);
        float c7Max = Max3(c709);
        float chroma7 = c7Max - Min3(c709);
        float sat = (c7Max > 1e-12) ? saturate(chroma7 / max(c7Max, 1e-12)) : 0.0;

        float sLuma = LinearToSrgb(saturate(yPos * gain));
        float mSilver = SilverLuma(contrasted);
        float darken;

        [branch]
        if (tech == 0 || tech == 3) // Subtle and Color: opponent-chroma lobes protecting amber and skin tones while muting green and cyan
        {
            float chW = chroma7 * chroma7 * rcp(chroma7 * chroma7 + 1e-8 * c7Max * c7Max + 1e-12);
            float xc = (c709.r - c709.g) * 0.70710678;
            float yc = (c709.r + c709.g - 2.0 * c709.b) * 0.40824829;
            float invR = rsqrt(xc * xc + yc * yc + 1e-12);
            float ux = xc * invR;
            float uy = yc * invR;
            float cWarm = saturate(0.7431448 * ux + 0.6691306 * uy);
            float warmHue = chW * cWarm * exp(3.5 * (cWarm - 1.0));
            float cGC = saturate(-ux);
            float greenHue = chW * cGC * exp(2.0 * (cGC - 1.0));
            float hueMod = 1.0 - 0.42 * warmHue + 0.18 * greenHue;

            desat = saturate(0.58 * hueMod * effAmt * (1.0 - 0.16 * smoothstep(0.65, 1.0, sLuma)));
            darken = 1.0 - 0.14 * effAmt * sat * (1.0 - 0.40 * warmHue);
        }
        else [branch] if (tech == 2) // Intense: strong desaturation and darkening with highlight protection
        {
            desat = SoftCap86(0.86 * effAmt * (1.0 - 0.14 * smoothstep(0.78, 1.0, sLuma)));
            darken = 1.0 - 0.30 * effAmt * sat * (1.0 - 0.40 * smoothstep(0.55, 1.0, sLuma));
        }
        else // Balanced: uniform desaturation and highlight-protected darkening
        {
            desat = saturate(0.68 * effAmt * (1.0 - 0.22 * smoothstep(0.65, 1.0, sLuma)));
            darken = 1.0 - 0.20 * effAmt * sat * (1.0 - 0.55 * smoothstep(0.45, 1.0, sLuma));
        }

        // Darken saturated colors during desaturation to keep hues dense
        outWork = lerp(contrasted, mSilver * darken, desat);
    }

    [branch]
    if (effTone > 0.0)
        outWork = ApplyToneCast(outWork, WorkLuma(outWork), effTone, toneMode);

#if !SD_IS_HDR
    // Saturation-gated SDR headroom compression keeps neutral white 1.0 exact with a C1 tail
    float inMax = Max3(pos);
    float ceiling = 1.0;
    [branch]
    if (inMax > 1.0)
        ceiling = (tech == 3) ? inMax : EvalTail(inMax, TailSlope(effAmt, tech), 0.75);

    float outMax = Max3(outWork);
    float outSat = (outMax > 1e-12) ? saturate((outMax - Min3(outWork)) / max(outMax, 1e-12)) : 0.0;
    float cap = ceiling * (1.0 - 0.06 * outSat * saturate(max(effAmt, effTone)));
    float over = max(outMax - cap, 0.0);
    [branch]
    if (over > 0.0)
    {
        float span = ceiling - cap;
        float t = (span > 1e-7) ? (cap + span * (over / max(over + span, 1e-12))) : ceiling;
        outWork *= (t / max(outMax, 1e-12));
    }
#endif

    // Scale negative out-of-gamut scRGB channels proportionally with contrast and remaining saturation
    return float4(FromLinearWork(outWork + neg * (gain * (1.0 - desat))), src.a);
}

technique SD_BleachBypass <
    ui_label = "SD Bleach Bypass";
    ui_tooltip = "Increases contrast, deepens shadows and mutes color for a bleach-bypass film look.";
>
{
    pass
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_BleachBypass;
    }
}
