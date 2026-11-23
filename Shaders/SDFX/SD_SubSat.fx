// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform float cAmount <
    ui_type = "slider";
    ui_min = -1.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Darkens saturated colors above 0; lightens and desaturates them below 0.\nCtrl+Click to enter values beyond -1 or 1.";
> = 0.50;

uniform float cSeparation <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Separation";
    ui_tooltip = "0 adjusts RGB channels uniformly.\n1 widens channel differences for deeper color or softer pastels.";
> = 0.50;

uniform float cRange <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Range";
    ui_tooltip = "Sets how far the effect extends from dark toward bright colors.";
> = 1.00;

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
    #ifndef SD_REFERENCE_WHITE
        #define SD_REFERENCE_WHITE 203.0
    #endif
#endif

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }
float Min3(float3 c) { return min(c.r, min(c.g, c.b)); }

// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float3 SafePow(float3 x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : float3(0.0, 0.0, 0.0); }

#if BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4
// Per-channel saturation math uses BT.709 primaries to match SDR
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

#if SD_IS_HDR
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

float3 ToLinear709(float3 c)
{
#if BUFFER_COLOR_SPACE == 2   // scRGB
    return c * (80.0 / max((float)(SD_REFERENCE_WHITE), 1.0));
#elif BUFFER_COLOR_SPACE == 3 // HDR10 (PQ)
    float3 p = SafePow(saturate(c), 1.0 / 78.84375);
    float3 lin = SafePow(max(p - 0.8359375, 0.0) / max(18.8515625 - 18.6875 * p, 1e-6), 1.0 / 0.1593017578125);
    return Bt2020ToBt709(lin * (10000.0 / max((float)(SD_REFERENCE_WHITE), 1.0)));
#else                         // HLG (0.265 scene light matches BT.2408 reference white)
    float3 e = saturate(c);
    float3 scene = e <= 0.5
        ? e * e * (1.0 / 3.0)
        : (exp((e - 0.55991073) / 0.17883277) + 0.28466892) * (1.0 / 12.0);
    return Bt2020ToBt709(scene * (1.0 / 0.265));
#endif
}

float3 FromLinear709(float3 l)
{
#if BUFFER_COLOR_SPACE == 2   // scRGB
    return SanitizeFinite(l * (max((float)(SD_REFERENCE_WHITE), 1.0) / 80.0), -65504.0, 65504.0);
#elif BUFFER_COLOR_SPACE == 3 // HDR10 (PQ)
    float3 bt2020 = saturate(Bt709ToBt2020(l) * (max((float)(SD_REFERENCE_WHITE), 1.0) / 10000.0));
    float3 y = SafePow(bt2020, 0.1593017578125);
    float3 pq = SafePow((0.8359375 + 18.8515625 * y) / (1.0 + 18.6875 * y), 78.84375);
    // Keep zero exact instead of returning the PQ offset floor
    return bt2020 > 0.0 ? pq : float3(0.0, 0.0, 0.0);
#else                         // HLG
    float3 scene = saturate(Bt709ToBt2020(l) * 0.265);
    return scene <= (1.0 / 12.0)
        ? sqrt(3.0 * scene)
        : 0.17883277 * log(max(12.0 * scene - 0.28466892, 1e-7)) + 0.55991073;
#endif
}
#endif

float4 PS_SD_SubSat(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float rawAmt = SanitizeFinite(cAmount, -65504.0, 65504.0);

    [branch]
    if (rawAmt == 0.0)
        return src;

    float3 safeSrc = SanitizeFinite(src.rgb, -65504.0, 65504.0);

#if SD_IS_HDR
    float3 lin = ToLinear709(safeSrc);
    float3 work = LinearToSrgb(lin);
    float3 negLin = min(lin, 0.0);
#else
    float3 work = safeSrc;
    float3 neg = min(work, 0.0);
#endif

    float3 color = max(work, 0.0);
    float cMax = Max3(color);
    float chroma = cMax - Min3(color);

    [branch]
    if (chroma <= max(1e-7, 1e-5 * cMax))
        return float4(safeSrc, src.a);

    float rcpMax = rcp(cMax);
    float3 u = color * rcpMax;
    float3 u2 = u * u;
    float3 u4 = u2 * u2;
    float l4 = sqrt(sqrt(u4.r + u4.g + u4.b));

    float w = 1.0;
    float deep = 1.0 - SanitizeFinite(cRange, 0.0, 1.0);
    [branch]
    if (deep > 0.0)
    {
        float mean = (color.r + color.g + color.b) * (1.0 / 3.0);
        float rate = deep * (1.60 + 1.10 * deep);
        w *= 1.0 - smoothstep(0.0, 1.0, mean * rate);
    }

    float hrol = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    // Smooth L8 peak norm tracks bright primaries in SDR and peaks in HDR without channel-crossing kinks
    [branch]
    if (hrol > 0.0)
    {
        float peak = cMax * sqrt(sqrt(sqrt(dot(u4, u4))));
        w *= 1.0 - hrol * smoothstep(0.40, 1.15, peak);
    }

    [branch]
    if (w <= 0.0)
        return float4(safeSrc, src.a);

    // Quadratic opponent saturation s2 stays smooth across neutral and channel boundaries; dot(u, u) is at least 1
    float3 diff = float3(u.r - u.g, u.g - u.b, u.b - u.r);
    float s2 = saturate(0.5 * dot(diff, diff) * rcp(u2.r + u2.g + u2.b));
    float sep = SanitizeFinite(cSeparation, 0.0, 1.0);
    float3 outColor;
    float lift = 0.0;

    [branch]
    if (rawAmt > 0.0)
    {
        float3 cRel = saturate(u * rcp(l4));
        float sep2 = sep * sep;
        float sEff = s2 * (1.0 + sep2 * (-0.20 + 0.70 * s2));
        float baseDrop = 1.00 + 0.30 * sep + 0.55 * sep2;
        float sepDrop = 2.15 * sep;
        float powK = 1.35 * sep2;
        float3 drop = sEff * (baseDrop + sepDrop * (1.0 - cRel)) * rawAmt;
        outColor = color * rcp(1.0 + drop);
        [branch]
        if (powK > 0.0)
            outColor *= SafePow(cRel, powK * rawAmt * sEff);
    }
    else
    {
        float a = -rawAmt;
        float kLift = (1.00 + 0.85 * sep) * s2 * a;
        lift = kLift * rcp(1.0 + kLift);
        // 3^(-1/4) normalizes the L4 norm so neutral tones map to their exact value
        float level = cMax * l4 * 0.7598356856515925;
        outColor = lerp(color, float3(level, level, level), lift);
    }

    float3 resWork = lerp(color, outColor, w);

#if SD_IS_HDR
    // Negative Amount pulls negative linear channels inward toward 0 to stay inside BT.2020 gamut
    float3 outPosLin = SrgbToLinear(resWork);
    float negScale;
    if (rawAmt > 0.0)
    {
        float3 posLin = max(lin, 0.0);
        negScale = (outPosLin.r + outPosLin.g + outPosLin.b) * rcp(max(posLin.r + posLin.g + posLin.b, 1e-30));
    }
    else
    {
        negScale = 1.0 - w * lift;
    }
    return float4(FromLinear709(outPosLin + negLin * negScale), src.a);
#else
    float negScale;
    if (rawAmt > 0.0)
    {
        float gain = (outColor.r + outColor.g + outColor.b) * rcp(color.r + color.g + color.b);
        negScale = lerp(1.0, gain, w);
    }
    else
    {
        negScale = 1.0 - w * lift;
    }
    return float4(resWork + neg * negScale, src.a);
#endif
}

technique SD_SubSat <
    ui_label = "SD Subtractive Saturation";
    ui_tooltip = "Darkens or softens saturated colors while keeping neutral tones unchanged.";
>
{
    pass
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_SubSat;
    }
}
