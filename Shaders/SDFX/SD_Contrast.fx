// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform float cAmount <
    ui_type = "slider";
    ui_min = -1.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Increases contrast above 0 and softens it below 0.\nCtrl+Click to enter values beyond -1 or 1.";
> = 0.50;

uniform float cPivot <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Pivot";
    ui_tooltip = "Sets the balance point between shadows and highlights.\nHigher values darken midtones when increasing contrast and brighten them when softening.";
> = 0.50;

uniform float cRgbMix <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Channel Mix";
    ui_tooltip = "0 keeps original saturation.\n1 scales RGB channels separately, linking saturation to contrast.";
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

#if BUFFER_COLOR_SPACE != 2
float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }
#endif

float Min3(float3 c) { return min(c.r, min(c.g, c.b)); }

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

// Sign-preserving slope-matched sRGB transfer avoids the IEC shadow slope kink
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

// Cancellation-free Mobius-warped algebraic sigmoid and exact inverse on sRGB signal [0, 1]
float CurveSignal(float s, float k, float p, bool isSoften)
{
    float denom = (1.0 - 2.0 * p) * s + p;
    float rcpDen = rcp(denom);
    float u = (1.0 - p) * s * rcpDen;
    float v = p * (1.0 - s) * rcpDen;
    float t = (s - p) * rcpDen;
    float absT = abs(t);

    // Denominators stay at least 1.0 to avoid movc 0/0 NaN on untaken SIMD lanes
    float edge;
    [branch]
    if (isSoften)
    {
        float d = sqrt(1.0 + 4.0 * k * u * v);
        edge = (2.0 * (1.0 + k) * u * v) * rcp(d * (d + absT));
    }
    else
    {
        float a = sqrt(1.0 + k) * absT;
        float b = sqrt(1.0 + k * t * t);
        edge = (2.0 * u * v) * rcp(b * (b + a));
    }

    float up = (t < 0.0) ? edge : (1.0 - edge);
    float vp = (t < 0.0) ? (1.0 - edge) : edge;
    return (p * up) * rcp(p * up + (1.0 - p) * vp);
}

float EvalTail(float x, float m1)
{
    float d = x - 1.0;
    float t = 1.0 + 2.5 * d;
    return x + (m1 - 1.0) * d * rcp(t * t);
}

// Diffuse [0, 1] runs in sRGB signal space; values above 1.0 use a C1 monotonic specular tail
float EvalCurve(float x, float k, float p, float m1, bool isSoften)
{
    float res = 0.0;
    if (x > 1.0)
        res = EvalTail(x, m1);
    else
        res = SrgbToLinear(CurveSignal(LinearToSrgb(saturate(x)), k, p, isSoften));
    return res;
}

// Vectorized 3-channel curve evaluation; negative wide-gamut channels follow lumaGain
float3 EvalCurveRgb(float3 x, float k, float p, float m1, bool isSoften, float lumaGain)
{
    float3 posX = max(x, 0.0);
    float3 s = LinearToSrgb(saturate(posX));
    float3 rcpDen = rcp((1.0 - 2.0 * p) * s + p);
    float3 u = (1.0 - p) * s * rcpDen;
    float3 v = p * (1.0 - s) * rcpDen;
    float3 t = (s - p) * rcpDen;
    float3 absT = abs(t);

    float3 edge;
    [branch]
    if (isSoften)
    {
        float3 d = sqrt(1.0 + 4.0 * k * u * v);
        edge = (2.0 * (1.0 + k) * u * v) * rcp(d * (d + absT));
    }
    else
    {
        float3 a = sqrt(1.0 + k) * absT;
        float3 b = sqrt(1.0 + k * t * t);
        edge = (2.0 * u * v) * rcp(b * (b + a));
    }

    float3 up = (t < 0.0) ? edge : (1.0 - edge);
    float3 vp = (t < 0.0) ? (1.0 - edge) : edge;
    float3 curved = SrgbToLinear((p * up) * rcp(p * up + (1.0 - p) * vp));
    float3 dt = max(posX - 1.0, 0.0);
    float3 tt = 1.0 + 2.5 * dt;
    float3 tail = posX + (m1 - 1.0) * dt * rcp(tt * tt);
    return (x > 1.0) ? tail : ((x > 0.0) ? curved : (x * lumaGain));
}

float4 PS_SD_Contrast(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float rawAmt = SanitizeFinite(cAmount, -65504.0, 65504.0);

    [branch]
    if (rawAmt == 0.0)
        return src;

    float3 lin = ToLinearWork(SanitizeFinite(src.rgb, -65504.0, 65504.0));

    bool isSoften = (rawAmt < 0.0);
    float amt = abs(rawAmt);
    float k = 2.0 * amt * rcp(1.0 + amt);
    float p = 0.22 + 0.50 * SanitizeFinite(cPivot, 0.0, 1.0);
    float m1 = isSoften ? (1.0 + k) : rcp(1.0 + k);
    float mixVal = SanitizeFinite(cRgbMix, 0.0, 1.0);
    float minChan = Min3(lin);

    float lumaGain = m1;
    float3 lumaLin = lin;

    [branch]
    if (mixVal < 1.0 || minChan < 0.0)
    {
        float yPos = max(WorkLuma(lin), 0.0);
        float keyLin = sqrt(0.5 * dot(lin, lin) * (1.0 / 3.0) + 0.5 * yPos * yPos);
        lumaGain = (keyLin > 1e-6) ? (EvalCurve(keyLin, k, p, m1, isSoften) * rcp(max(keyLin, 1e-6))) : m1;
        lumaLin = lin * lumaGain;

#if !SD_IS_HDR
        [branch]
        if (mixVal < 1.0)
        {
            // C2 headroom limiter prevents SDR clipping while passing float values above 1.0 smoothly
            float cMax = Max3(lin);
            float ceiling = 1.0;
            [branch]
            if (cMax > 1.0)
                ceiling = max(cMax, 1.0 + 2.0 * max(EvalTail(cMax, m1) - 1.0, 0.0));

            float3 deltaAll = lumaLin - lin;
            float3 u = max(deltaAll, 0.0) * rcp(max(ceiling - lin, 1e-12));
            float uMax = Max3(u);
            // U equals uMax times L4(u / uMax) which is at most uMax * 3^(1/4), so uMax at or below 0.5698 cannot exceed 0.75
            [branch]
            if (uMax > 0.5698)
            {
                float3 un = u * rcp(max(uMax, 1e-30));
                float3 un2 = un * un;
                float U = uMax * sqrt(sqrt(dot(un2, un2)));
                const float t0 = 0.75;
                if (U > t0)
                {
                    float ec = min((U - t0) * (1.0 / (1.0 - t0)), 1e8);
                    float gCap = t0 + (1.0 - t0) * (ec * rsqrt(1.0 + ec * ec));
                    lumaLin = lin + (gCap * rcp(max(U, 1e-30))) * deltaAll;
                }
            }
        }
#elif BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4
        [branch]
        if (mixVal < 1.0 && isSoften)
        {
            // Smooth C1 peak-headroom guard keeps softened HLG and PQ peaks from hard-clipping
#if BUFFER_COLOR_SPACE == 3
            float peakLim = 10000.0 / max((float)(SD_REFERENCE_WHITE), 1.0);
#else
            float peakLim = 1.0 / 0.265;
#endif
            float lMax = Max3(lumaLin);
            float knee = 0.90 * peakLim;
            if (lMax > knee)
            {
                float span = peakLim - knee;
                float over = lMax - knee;
                float capped = knee + span * (over * rcp(over + span));
                lumaLin *= (capped * rcp(max(lMax, 1e-30)));
            }
        }
#endif
    }

    float3 outLin = lumaLin;

    [branch]
    if (mixVal > 0.0)
    {
        float3 rgbLin = EvalCurveRgb(lin, k, p, m1, isSoften, lumaGain);
        outLin = (mixVal < 1.0) ? lerp(lumaLin, rgbLin, mixVal) : rgbLin;
    }

    return float4(FromLinearWork(outLin), src.a);
}

technique SD_Contrast <
    ui_label = "SD Contrast";
    ui_tooltip = "Increases or decreases midtone contrast without lifting pure black.";
>
{
    pass
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Contrast;
    }
}
