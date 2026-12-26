// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform float cAmount <
    ui_type = "slider";
    ui_min = -1.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Darkens saturated colors above 0 and softens them into pastels below 0.\nCtrl+Click to enter values beyond -1 or 1.";
> = 0.50;

uniform float cSeparation <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Separation";
    ui_tooltip = "0 applies the effect evenly across channels and saturation levels.\n1 focuses on highly saturated colors and widens channel differences.";
> = 0.50;

uniform float cPreserveLuma <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Preserve Luma";
    ui_tooltip = "0 lets brightness shift with the effect.\n1 preserves perceived brightness.";
> = 0.00;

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
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Highlight Rolloff";
    ui_tooltip = "Reduces the effect on bright peaks and HDR highlights.";
> = 0.00;

uniform float cShadowRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Shadow Rolloff";
    ui_tooltip = "Reduces the effect in shadows.";
> = 0.00;

#define SD_IS_HDR (BUFFER_COLOR_SPACE == 2 || BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4)

// Target nits for scRGB and HDR10 (ITU-R BT.2408 default)
#if BUFFER_COLOR_SPACE == 2 || BUFFER_COLOR_SPACE == 3
    #if !defined(SD_REFERENCE_WHITE)
        #define SD_REFERENCE_WHITE 203.0
    #endif
#endif

// Cap working buffers at 1080p equivalent to keep pooled VRAM and refine cost bounded through 8K
#if BUFFER_HEIGHT <= 2160
    #define SD_SUBSAT_SCALE 2
#else
    #define SD_SUBSAT_SCALE 4
#endif

#define SD_SUBSAT_WORK_W ((BUFFER_WIDTH  + SD_SUBSAT_SCALE - 1) / SD_SUBSAT_SCALE)
#define SD_SUBSAT_WORK_H ((BUFFER_HEIGHT + SD_SUBSAT_SCALE - 1) / SD_SUBSAT_SCALE)

texture SD_SubSat_TexA < pooled = true; > { Width = SD_SUBSAT_WORK_W; Height = SD_SUBSAT_WORK_H; Format = RGBA16F; };
texture SD_SubSat_TexB < pooled = true; > { Width = SD_SUBSAT_WORK_W; Height = SD_SUBSAT_WORK_H; Format = RGBA16F; };
texture SD_SubSat_TexI < pooled = true; > { Width = SD_SUBSAT_WORK_W; Height = SD_SUBSAT_WORK_H; Format = RGBA16F; };
sampler sSD_SubSat_A { Texture = SD_SubSat_TexA; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_SubSat_B { Texture = SD_SubSat_TexB; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_SubSat_I { Texture = SD_SubSat_TexI; AddressU = CLAMP; AddressV = CLAMP; };

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }
float Min3(float3 c) { return min(c.r, min(c.g, c.b)); }

// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float SafePow(float x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : 0.0; }
float3 SafePow(float3 x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : float3(0.0, 0.0, 0.0); }

#if SD_IS_HDR
// Per-channel saturation math uses BT.709 primaries to match SDR
float3 Bt709ToBt2020(float3 c)
{
    return float3(dot(c, float3(0.6274039, 0.3292830, 0.0433131)),
                  dot(c, float3(0.0690973, 0.9195404, 0.0113623)),
                  dot(c, float3(0.0163914, 0.0880133, 0.8955953)));
}
#endif

#if BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4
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

#if SD_IS_HDR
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

float LinLuma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

#if SD_IS_HDR
float3 ToEdgeLin(float3 c) { return ToLinear709(c); }
#else
// Gamma-2 proxy matches optical linear-light blending without per-tap sRGB pow cost
float3 ToEdgeLin(float3 c) { return c * abs(c); }
float3 FromEdgeLin(float3 l) { return (l >= 0.0 ? float3(1.0, 1.0, 1.0) : float3(-1.0, -1.0, -1.0)) * sqrt(abs(l)); }
#endif

float3 FetchLin(float2 uv) { return ToEdgeLin(SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(uv, 0.0, 0.0)).rgb, -65504.0, 65504.0)); }

// Lift the [0, 1] ceiling smoothly when inputs exceed 1.0
float3 LimitHeadroom(float3 linCand, float3 linBase, float3 linIn)
{
#if SD_IS_HDR
    // Scale-normalized L8 norm over reference white and input stays C-infinity smooth across 1.0 and channel crossings
    float m = max(1.0, Max3(linIn));
    float invM = rcp(m);
    float3 u = linIn * invM;
    float3 u2 = u * u;
    float3 u4 = u2 * u2;
    float s = invM * invM;
    float s2 = s * s;
    float ceiling = m * sqrt(sqrt(sqrt(s2 * s2 + dot(u4, u4))));
#else
    float3 ex = max(linIn - 1.0, 0.0);
    float e2 = dot(ex, ex);
    float ceiling = 1.0 + e2 * rcp(sqrt(e2 + 0.01) + 0.1);
#endif
    float3 delta = max(linCand - linBase, 0.0);
    float3 uH = delta * rcp(max(ceiling - linBase, 1e-12));
    float uMax = Max3(uH);
    // L4 norm is at most uMax * 3^(1/4), so uMax at or below 0.5698 cannot exceed t0 = 0.75
    if (uMax > 0.5698)
    {
        float3 un = uH * rcp(max(uMax, 1e-30));
        float3 un2 = un * un;
        float U = uMax * sqrt(sqrt(dot(un2, un2)));
        const float t0 = 0.75;
        if (U > t0)
        {
            float ec = min((U - t0) * (1.0 / (1.0 - t0)), 1e8);
            float gCap = t0 + (1.0 - t0) * (ec * rsqrt(1.0 + ec * ec));
            linCand = linBase + (gCap * rcp(max(U, 1e-30))) * (linCand - linBase);
        }
    }
    return linCand;
}

#if SD_IS_HDR
// Limit negative energy in BT.2020 so a BT.709 channel crossing zero cannot switch the limiting gain
float3 ScaleWideGamutNeg(float3 posIn, float3 outPos, float3 neg)
{
    float posSum = posIn.r + posIn.g + posIn.b;
    float gain = 1.0;
    [branch]
    if (posSum > 1e-12 && dot(neg, float3(1.0, 1.0, 1.0)) < 0.0)
    {
        float sumRatio = (outPos.r + outPos.g + outPos.b) * rcp(max(posSum, 1e-12));
        float3 needed = min(Bt709ToBt2020(-neg), Bt709ToBt2020(posIn));
        float3 available = Bt709ToBt2020(outPos);
        gain = min(sumRatio, Min3(available * rcp(max(needed, 1e-30))));
    }
    return outPos + neg * gain;
}
#endif

// Absorbing the smooth L4 white floor deepens purity first so restoring luma does not undo subtractive darkening
float3 ApplyPreserveLuma(float yIn, float yOut, float3 linOut, float rawAmt, float sep, float pLuma, float w, float s2, out float3 linAbs, out bool valid)
{
    float s22 = s2 * s2;
    float sGate = s22 * rcp(s22 + 0.015);

    float loMax = Max3(linOut);
    float3 uo = linOut * rcp(max(loMax, 1e-30));
    float3 p = float3(uo.g * uo.b, uo.r * uo.b, uo.r * uo.g);
    float pMax = Max3(p);
    float w4 = 0.0;
    if (pMax > 1e-30)
    {
        float3 pn = p * rcp(pMax);
        float3 pn2 = pn * pn;
        float denom = pMax * sqrt(sqrt(dot(pn2, pn2)));
        w4 = loMax * (uo.r * uo.g * uo.b) * rcp(denom);
    }
    float kAbs = (1.85 + 2.45 * sep) * rawAmt * w * pLuma * sGate;
    float absorb = w4 * (kAbs * rcp(1.0 + kAbs));
    linAbs = linOut - absorb;
    float yAbs = max(yOut - absorb, 0.0);

    float3 res = linOut;
    valid = (yIn > 1e-30) && (yOut > max(1e-30, yIn * 1e-24)) && (yAbs > max(1e-30, yOut * 1e-24));
    if (valid)
    {
        float gFull = yIn * rcp(max(yOut, 1e-30));
        float gLuma = (pLuma < 1.0) ? SafePow(gFull, pLuma) : gFull;
        // Partial luma pullback offsets the Helmholtz-Kohlrausch brightness boost of purer hues
        float hkFactor = SafePow(saturate(yAbs * rcp(max(yOut, 1e-30))), 0.20);
        float gTot = (yOut * rcp(max(yAbs, 1e-30))) * gLuma * hkFactor;
        res = linAbs * gTot;
    }
    return res;
}

// HDR passes BT.709 linear in and out while SDR stays in signal space
float3 ApplySubSatCore(float3 inputCol, float rawAmt, float sep, float pLuma, float deep, float hrol, float srol, out bool changed)
{
    changed = false;
    float3 result = inputCol;
#if SD_IS_HDR
    float3 work = LinearToSrgb(inputCol);
#else
    float3 work = inputCol;
#endif
    float3 neg = min(inputCol, 0.0);
    float3 color = max(work, 0.0);
    float cMax = Max3(color);
    float chroma = cMax - Min3(color);

    if (chroma > max(1e-7, 1e-5 * cMax))
    {
        float3 u = color * rcp(max(cMax, 1e-7));
        float3 u2 = u * u;
        float3 u4 = u2 * u2;

        float w = 1.0;
        [branch]
        if (deep > 0.0)
            w *= 1.0 - smoothstep(0.0, 1.0, (color.r + color.g + color.b) * (1.0 / 3.0) * deep * (1.60 + 1.10 * deep));

        // Smooth L8 peak norm tracks bright primaries in SDR and peaks in HDR without channel-crossing kinks
        [branch]
        if (hrol > 0.0)
        {
#if SD_IS_HDR
            w *= 1.0 - hrol * smoothstep(0.40, 1.15, cMax * sqrt(sqrt(sqrt(dot(u4, u4)))));
#else
            w *= 1.0 - hrol * smoothstep(0.40, 1.00, cMax * sqrt(sqrt(sqrt(dot(u4, u4)))));
#endif
        }

        // Quadratic signal-luma ease keeps dark ramps monotonic while staying orthogonal to bright highlights
        [branch]
        if (srol > 0.0)
        {
            float sh = saturate(1.0 - LinLuma(color) * (1.0 / 0.55));
            w *= 1.0 - srol * (sh * sh);
        }

        if (w > 0.0)
        {
            changed = true;
            // Quadratic opponent saturation s2 stays smooth across neutral and channel boundaries; dot(u, u) is at least 1
            float3 d = u - u.gbr;
            float s2 = saturate(0.5 * dot(d, d) * rcp(u2.r + u2.g + u2.b));

            if (rawAmt > 0.0)
            {
                float l4 = sqrt(sqrt(u4.r + u4.g + u4.b));
                float3 cRel = saturate(u * rcp(l4));
                float sep2 = sep * sep;
                float sEff = s2 * (1.0 + sep2 * (-0.20 + 0.70 * s2));
                float3 outColor = color * rcp(1.0 + sEff * ((1.00 + 0.30 * sep + 0.55 * sep2) + 2.15 * sep * (1.0 - cRel)) * rawAmt);
                float powK = 1.35 * sep2;
                [branch]
                if (powK > 0.0)
                    outColor *= SafePow(cRel, powK * rawAmt * sEff);

                float3 resWork = lerp(color, outColor, w);
#if SD_IS_HDR
                float3 outPos = SrgbToLinear(resWork);
                float3 posIn = max(inputCol, 0.0);
                if (pLuma > 0.0)
                {
                    float yIn = max(LinLuma(inputCol), 0.0);
                    float yOut = max(LinLuma(ScaleWideGamutNeg(posIn, outPos, neg)), 0.0);
                    float3 linAbs;
                    bool lumaValid;
                    float3 linCand = ApplyPreserveLuma(yIn, yOut, outPos, rawAmt, sep, pLuma, w, s2, linAbs, lumaValid);
                    if (lumaValid)
                        outPos = LimitHeadroom(linCand, linAbs, posIn);
                }
                result = ScaleWideGamutNeg(posIn, outPos, neg);
#else
                if (pLuma > 0.0)
                {
                    float3 linIn = SrgbToLinear(color);
                    float3 linOut = SrgbToLinear(resWork);
                    float3 linAbs;
                    bool lumaValid;
                    float3 linCand = ApplyPreserveLuma(LinLuma(linIn), LinLuma(linOut), linOut, rawAmt, sep, pLuma, w, s2, linAbs, lumaValid);
                    if (lumaValid)
                        resWork = LinearToSrgb(LimitHeadroom(linCand, linAbs, linIn));
                }
                float negScale = (pLuma > 0.0)
                    ? (resWork.r + resWork.g + resWork.b) * rcp(max(color.r + color.g + color.b, 1e-30))
                    : lerp(1.0, (outColor.r + outColor.g + outColor.b) * rcp(max(color.r + color.g + color.b, 1e-30)), w);
                result = resWork + neg * negScale;
#endif
            }
            else
            {
                float a = -rawAmt;
                float s22 = s2 * s2;
                float sBroad = s2 * rcp(s2 + 0.15);
                float sHigh = s22 * rcp(s22 + 0.06);
                float sCurve = lerp(sBroad, sHigh, sep);
                float kDes = (0.70 + 1.45 * sep) * a * sCurve;
                float desT = w * (kDes * rcp(1.0 + kDes));
#if SD_IS_HDR
                float3 linIn = inputCol;
                float yIn = max(LinLuma(inputCol), 0.0);
#else
                float3 linIn = SrgbToLinear(color);
                float yIn = LinLuma(linIn);
#endif
                // Perceptual Oklab desaturation in cube-root LMS avoids linear-RGB hue shifts on pastels
                float3 lmsIn = float3(
                    dot(linIn, float3(0.4122214708, 0.5363325363, 0.0514459929)),
                    dot(linIn, float3(0.2119034982, 0.6806995452, 0.1073969566)),
                    dot(linIn, float3(0.0883024619, 0.2817188376, 0.6299787005)));
#if BUFFER_COLOR_SPACE == 2
                float3 lmsC = (lmsIn >= 0.0 ? float3(1.0, 1.0, 1.0) : float3(-1.0, -1.0, -1.0)) * SafePow(abs(lmsIn), 1.0 / 3.0);
#else
                float3 lmsC = SafePow(lmsIn, 1.0 / 3.0);
#endif
                float okL = dot(lmsC, float3(0.2104542553, 0.7936177850, -0.0040720403));
                float3 lmsDes = lerp(lmsC, float3(okL, okL, okL), desT);
                float3 lms3 = lmsDes * lmsDes * lmsDes;
                float3 linDes = float3(
                    dot(lms3, float3( 4.0767416613, -3.3077115901,  0.2309699287)),
                    dot(lms3, float3(-1.2684380041,  2.6097574004, -0.3413193963)),
                    dot(lms3, float3(-0.0041960865, -0.7034186144,  1.7076147009)));
#if !SD_IS_HDR
                linDes = max(linDes, 0.0);
#endif
                float yDes = LinLuma(linDes);
#if BUFFER_COLOR_SPACE == 2
                // Outside the physical LMS cone Oklab luma can cross zero, so blend smoothly to exact-luma linear desaturation
                float3 linLin = lerp(linIn, float3(yIn, yIn, yIn), desT);
                float rY = (yIn > 1e-30) ? (yDes * rcp(max(yIn, 1e-30))) : 0.0;
                float wOk = smoothstep(0.45, 0.75, rY) * (1.0 - smoothstep(1.60, 2.50, rY));
                float3 linOk = linDes * (yIn * rcp(max(yDes, max(0.45 * yIn, 1e-30))));
                linDes = lerp(linLin, linOk, wOk);
#else
                if (yIn > 1e-30 && yDes > 1e-30)
                    linDes *= yIn * rcp(max(yDes, 1e-30));
#endif
                float kLift = (0.18 + 0.28 * sep) * a * w * sHigh * (1.0 - pLuma);
                // Rational cap keeps exp2 finite at arbitrary Ctrl+Click negative amounts
                float liftGain = exp2(kLift * rcp(1.0 + 0.70 * kLift));
                float3 linCand = linDes * liftGain;
#if SD_IS_HDR
                result = linCand;
#else
                [branch]
                if (pLuma < 1.0)
                    linCand = LimitHeadroom(linCand, linDes, linIn);
                result = LinearToSrgb(linCand) + neg * (1.0 - desT);
#endif
            }
        }
    }

    return result;
}

// Isotropic 13-tap RGB guided filter (two-pass algebraic form bounds live registers)
float3 EvalLocalWgf(sampler sWork, float2 uv, float3 iEval, float3 cI, float4 cPW, float2 radUv, bool fullRes, out float hullW, out bool isZero)
{
    static const float3 cRing[12] = {
        float3( 0.4500000,  0.0000000, 0.8), float3( 0.0000000,  0.4500000, 0.8),
        float3(-0.4500000,  0.0000000, 0.8), float3( 0.0000000, -0.4500000, 0.8),
        float3( 0.9238795,  0.3826834, 0.7), float3( 0.3826834,  0.9238795, 0.7),
        float3(-0.3826834,  0.9238795, 0.7), float3(-0.9238795,  0.3826834, 0.7),
        float3(-0.9238795, -0.3826834, 0.7), float3(-0.3826834, -0.9238795, 0.7),
        float3( 0.3826834, -0.9238795, 0.7), float3( 0.9238795, -0.3826834, 0.7)
    };

    // Moments are centered at cI so the center tap contributes 0 and high-nit HDR keeps full fp32 precision
    float sumW = 0.5 * cPW.a;
    float3 sI = 0.0;
    float3 sII_d = 0.0, sII_o = 0.0;
    float3 minNbrI = 65504.0, maxNbrI = -65504.0;

    [loop]
    for (int i = 0; i < 12; ++i)
    {
        float2 suv = uv + cRing[i].xy * radUv;
        float3 Ik = tex2Dlod(sSD_SubSat_I, float4(suv, 0.0, 0.0)).rgb;
        float w = cRing[i].z * tex2Dlod(sWork, float4(suv, 0.0, 0.0)).a;
        float3 d = Ik - cI;

        minNbrI = min(minNbrI, Ik);
        maxNbrI = max(maxNbrI, Ik);
        sumW += w;
        sI += d * w;
        sII_d += (d * d) * w;
        sII_o += float3(d.r * d.g, d.r * d.b, d.g * d.b) * w;
    }

    float invW = rcp(max(sumW, 1e-12));
    float3 mI = sI * invW;
    float3 absMI = cI + mI;
    float3 cd = sII_d * invW - mI * mI + 1e-3 * max(dot(absMI, absMI), 0.02);
    float3 co = sII_o * invW - float3(mI.r * mI.g, mI.r * mI.b, mI.g * mI.b);

    float3 ir = float3(cd.y * cd.z - co.z * co.z, co.y * co.z - co.x * cd.z, co.x * co.z - co.y * cd.y);
    float3 ig = float3(ir.y, cd.x * cd.z - co.y * co.y, co.x * co.y - cd.x * co.z);
    float3 ib = float3(ir.z, ig.z, cd.x * cd.y - co.x * co.x);
    float invDet = rcp(max(dot(float3(cd.x, co.x, co.y), ir), 1e-18));

    float3 dI = (iEval - cI) - mI;
    float3 k = float3(dot(ir, dI), dot(ig, dI), dot(ib, dI)) * invDet;

    // Gate guided blend to the interior of the ring RGB box so local extrema keep exact pointwise response
    float3 over = max(minNbrI - iEval, 0.0) + max(iEval - maxNbrI, 0.0);
    float wBox = 1.0 - smoothstep(0.015, 0.08, Max3(over) * rcp(max(Max3(abs(iEval)), 0.05)));
    float span = Max3(maxNbrI - minNbrI);
    float inMargin = Max3(min(iEval - minNbrI, maxNbrI - iEval));
    hullW = wBox * smoothstep(0.001, 0.012, inMargin * rcp(max(span, 1e-4)));
    float3 outP = cPW.rgb;
    isZero = false;
    [branch]
    if (!fullRes || hullW > 0.0)
    {
        float3 outAcc = 0.0;
        float3 minP = cPW.rgb, maxP = cPW.rgb;
        float3 minOut = cI + cPW.rgb, maxOut = cI + cPW.rgb;
        float3 maxDrop = (cI > 1e-4) ? saturate(-cPW.rgb * rcp(max(cI, 1e-4))) : float3(0.0, 0.0, 0.0);

        [loop]
        for (int j = 0; j < 12; ++j)
        {
            float2 suv = uv + cRing[j].xy * radUv;
            float3 Ik = tex2Dlod(sSD_SubSat_I, float4(suv, 0.0, 0.0)).rgb;
            float4 pw = tex2Dlod(sWork, float4(suv, 0.0, 0.0));
            float3 Pk = pw.rgb;
            outAcc += (cRing[j].z * pw.a * (1.0 + dot(Ik - absMI, k))) * (Pk - cPW.rgb);
            float3 ok = Ik + Pk;
            minOut = min(minOut, ok);
            maxOut = max(maxOut, ok);
            minP = min(minP, Pk);
            maxP = max(maxP, Pk);
            maxDrop = max(maxDrop, (Ik > 1e-4) ? saturate(-Pk * rcp(max(Ik, 1e-4))) : float3(0.0, 0.0, 0.0));
        }

        outP = cPW.rgb + outAcc * invW;

        // Clamp to neighbor residual and output spans plus physical gain floor so rank-1 edges cannot overshoot
        outP = clamp(outP, minP, maxP);
        outP = clamp(outP, minOut - iEval, maxOut - iEval);
        outP = (iEval >= 0.0) ? max(outP, -maxDrop * iEval) : outP;

        isZero = Max3(max(abs(minP), abs(maxP))) <= 1e-6;
    }
    return outP;
}

float4 RefineWgfPass(sampler sWork, float2 uv, float radBase, bool markZero)
{
    float4 prev = tex2Dlod(sWork, float4(uv, 0.0, 0.0));
    float4 res = prev;

    [branch]
    if (prev.a <= 0.98)
    {
        float3 cI = tex2Dlod(sSD_SubSat_I, float4(uv, 0.0, 0.0)).rgb;
        float invLuma = rcp(max(LinLuma(max(cI, 0.0)), 0.05));
        float2 radUv = (radBase * max((float)(BUFFER_HEIGHT) * (1.0 / 1080.0), 1.0)) * float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);

        float hullW;
        bool isZero;
        float3 dGf = EvalLocalWgf(sWork, uv, cI, cI, prev, radUv, false, hullW, isZero);
        float3 dNew = lerp(prev.rgb, dGf, hullW * (1.0 - smoothstep(0.90, 0.98, prev.a)));

        // Multiplicative IRLS down-weights pixels whose residual shifted so wider passes lock onto pure endpoints
        float relShift = LinLuma(abs(dNew - prev.rgb)) * invLuma;
        res = (markZero && isZero)
            ? float4(0.0, 0.0, 0.0, 1.0)
            : float4(dNew, prev.a * rcp(1.0 + 100.0 * relShift * relShift + 20.0 * relShift));
    }

    return res;
}

// Push triangle off-screen in NDC to skip helper passes when cAmount is 0 or NaN
void VS_SD_SubSat_RT(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    position = (abs(cAmount) > 0.0) ? position : float4(2.0, 2.0, 0.0, 1.0);
}

void PS_SD_SubSat_Prepass(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 outWork : SV_Target0, out float4 outLin : SV_Target1)
{
    float rawAmt = SanitizeFinite(cAmount, -65504.0, 65504.0);
    float sep = SanitizeFinite(cSeparation, 0.0, 1.0);
    float pLuma = SanitizeFinite(cPreserveLuma, 0.0, 1.0);
    float deep = 1.0 - SanitizeFinite(cRange, 0.0, 1.0);
    float hrol = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float srol = SanitizeFinite(cShadowRolloff, 0.0, 1.0);
    float2 rcpSize = float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
    float resScale = max((float)(BUFFER_HEIGHT) * (1.0 / 1080.0), 1.0);

#if SD_SUBSAT_SCALE == 4
    float3 lin = 0.25 * (
        FetchLin(texcoord + float2(-rcpSize.x, -rcpSize.y)) +
        FetchLin(texcoord + float2( rcpSize.x, -rcpSize.y)) +
        FetchLin(texcoord + float2(-rcpSize.x,  rcpSize.y)) +
        FetchLin(texcoord + float2( rcpSize.x,  rcpSize.y)));
#if !SD_IS_HDR
    // Invert averaged edge-linear guide back to signal space so neutral 4x4 edges keep exact zero residual
    float3 safeSrc = FromEdgeLin(lin);
#endif
#else
    float3 safeSrc = SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(texcoord, 0.0, 0.0)).rgb, -65504.0, 65504.0);
    float3 lin = ToEdgeLin(safeSrc);
#endif
    bool dummy;
#if SD_IS_HDR
    float3 d0 = ApplySubSatCore(lin, rawAmt, sep, pLuma, deep, hrol, srol, dummy) - lin;
#else
    float3 d0 = ToEdgeLin(ApplySubSatCore(safeSrc, rawAmt, sep, pLuma, deep, hrol, srol, dummy)) - lin;
#endif

    // Two-stride flatness prior gives weight 1 on color plateaus and near 0 on blur transition slopes
    // Loop across H and V axes and center variance at lin to bound live registers and avoid HDR cancellation
    float2 st = (2.0 * resScale) * rcpSize;
    float chMax = Max3(abs(lin - lin.gbr));
    float3 dm5 = 0.0;
    float g2 = 0.0, s2 = 0.0, g2w = 0.0;

    [loop]
    for (int i = 0; i < 2; ++i)
    {
        float2 ax = (i == 0) ? float2(st.x, 0.0) : float2(0.0, st.y);
        float3 nA = FetchLin(texcoord - ax);
        float3 nB = FetchLin(texcoord + ax);
        chMax = max(chMax, Max3(max(abs(nA - nA.gbr), abs(nB - nB.gbr))));
        float3 dA = nA - lin;
        float3 dB = nB - lin;
        float3 g = dB - dA;
        g2 += dot(g, g);
        dm5 += dA + dB;
        s2 += dot(dA, dA) + dot(dB, dB);

        float3 wA = FetchLin(texcoord - 3.0 * ax);
        float3 wB = FetchLin(texcoord + 3.0 * ax);
        chMax = max(chMax, Max3(max(abs(wA - wA.gbr), abs(wB - wB.gbr))));
        float3 wg = wB - wA;
        g2w += dot(wg, wg);
    }

    g2 *= 0.25;
    g2w *= 0.25;
    dm5 *= 0.2;
    float3 m5 = lin + dm5;
    float v5 = max(0.2 * s2 - dot(dm5, dm5), 0.0);

    // Purely achromatic neighborhoods have zero residual everywhere, so skip refine and full-res WGF on neutral contours
    float wFlat = (chMax <= 1e-5 * max(Max3(abs(m5)), 1.0))
        ? 1.0
        : rcp(1.0 + 25.0 * (g2 + 0.5 * g2w) * rcp(v5 + 0.01 * max(dot(lin, lin), 0.02)));
    outWork = float4(SanitizeFinite(d0, -65504.0, 65504.0), wFlat);
    outLin = float4(SanitizeFinite(lin, -65504.0, 65504.0), 0.0);
}

float4 PS_SD_SubSat_Refine1(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target { return RefineWgfPass(sSD_SubSat_A, texcoord, 5.0, false); }
float4 PS_SD_SubSat_Refine2(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target { return RefineWgfPass(sSD_SubSat_B, texcoord, 11.0, false); }
float4 PS_SD_SubSat_Refine3(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target { return RefineWgfPass(sSD_SubSat_A, texcoord, 20.0, true); }

float4 PS_SD_SubSat(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float rawAmt = SanitizeFinite(cAmount, -65504.0, 65504.0);

    [branch]
    if (rawAmt == 0.0)
        return src;

    float3 safeSrc = SanitizeFinite(src.rgb, -65504.0, 65504.0);
    float sep = SanitizeFinite(cSeparation, 0.0, 1.0);
    float pLuma = SanitizeFinite(cPreserveLuma, 0.0, 1.0);
    float deep = 1.0 - SanitizeFinite(cRange, 0.0, 1.0);
    float hrol = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float srol = SanitizeFinite(cShadowRolloff, 0.0, 1.0);

    float3 lin = ToEdgeLin(safeSrc);
    bool ptChanged;
#if SD_IS_HDR
    float3 oPtLin = ApplySubSatCore(lin, rawAmt, sep, pLuma, deep, hrol, srol, ptChanged);
    float3 d0 = oPtLin - lin;
#else
    float3 outPt = ApplySubSatCore(safeSrc, rawAmt, sep, pLuma, deep, hrol, srol, ptChanged);
    float3 d0 = ToEdgeLin(outPt) - lin;
#endif

    // Flat interiors with untouched weights skip the full-res guided pass and return pointwise output bit-exact
    float4 ref = tex2Dlod(sSD_SubSat_B, float4(texcoord, 0.0, 0.0));
    [branch]
    if (ref.a < 0.96 || Max3(abs(ref.rgb - d0)) > max(1e-4, 2e-3 * Max3(abs(d0))))
    {
        float3 cI = tex2Dlod(sSD_SubSat_I, float4(texcoord, 0.0, 0.0)).rgb;
        float resScale = max((float)(BUFFER_HEIGHT) * (1.0 / 1080.0), 1.0);
        float2 radUv = (4.0 * resScale) * float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
        float hullW;
        bool zeroUnused;
        float3 dFin = EvalLocalWgf(sSD_SubSat_B, texcoord, lin, cI, ref, radUv, true, hullW, zeroUnused);
        float3 dDelta = (dFin - d0) * hullW;
        if (Max3(abs(dDelta)) > 1e-7)
        {
#if SD_IS_HDR
            float3 dOut = d0 + dDelta;
            if (rawAmt > 0.0 && Min3(lin) < 0.0)
            {
                float3 posLin = max(lin, 0.0);
                float3 candPos = max(posLin + ((lin >= 0.0) ? dOut : float3(0.0, 0.0, 0.0)), 0.0);
                oPtLin = ScaleWideGamutNeg(posLin, candPos, min(lin, 0.0));
            }
            else
                oPtLin = lin + dOut;
            ptChanged = true;
#else
            outPt = FromEdgeLin(lin + d0 + dDelta);
#endif
        }
    }

#if SD_IS_HDR
    [branch]
    if (!ptChanged)
        return float4(safeSrc, src.a);
    return float4(FromLinear709(oPtLin), src.a);
#else
    return float4(outPt, src.a);
#endif
}

technique SD_SubSat <
    ui_label = "SD Subtractive Saturation";
    ui_tooltip = "Darkens or softens saturated colors while keeping neutral tones unchanged.";
>
{
    pass Prepass
    {
        VertexShader = VS_SD_SubSat_RT;
        PixelShader = PS_SD_SubSat_Prepass;
        RenderTarget0 = SD_SubSat_TexA;
        RenderTarget1 = SD_SubSat_TexI;
    }
    pass Refine1
    {
        VertexShader = VS_SD_SubSat_RT;
        PixelShader = PS_SD_SubSat_Refine1;
        RenderTarget = SD_SubSat_TexB;
    }
    pass Refine2
    {
        VertexShader = VS_SD_SubSat_RT;
        PixelShader = PS_SD_SubSat_Refine2;
        RenderTarget = SD_SubSat_TexA;
    }
    pass Refine3
    {
        VertexShader = VS_SD_SubSat_RT;
        PixelShader = PS_SD_SubSat_Refine3;
        RenderTarget = SD_SubSat_TexB;
    }
    pass Apply
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_SubSat;
    }
}
