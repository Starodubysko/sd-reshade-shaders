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

float LinLuma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

#if SD_IS_HDR
float3 ToEdgeLin(float3 c) { return ToLinear709(c); }
#else
// Gamma-2 proxy matches optical linear-light blending without per-tap sRGB pow cost
float3 ToEdgeLin(float3 c) { return c * abs(c); }
float3 FromEdgeLin(float3 l) { return (l >= 0.0 ? float3(1.0, 1.0, 1.0) : float3(-1.0, -1.0, -1.0)) * sqrt(abs(l)); }
#endif

float3 FetchLin(float2 uv) { return ToEdgeLin(SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(uv, 0.0, 0.0)).rgb, -65504.0, 65504.0)); }

// HDR passes BT.709 linear in and out while SDR stays in signal space
float3 ApplySubSatCore(float3 inputCol, float rawAmt, float sep, float deep, float hrol, out bool changed)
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
        float3 u = color * rcp(cMax);
        float3 u2 = u * u;
        float3 u4 = u2 * u2;
        float l4 = sqrt(sqrt(u4.r + u4.g + u4.b));

        float w = 1.0;
        if (deep > 0.0)
            w *= 1.0 - smoothstep(0.0, 1.0, (color.r + color.g + color.b) * (1.0 / 3.0) * deep * (1.60 + 1.10 * deep));

        // Smooth L8 peak norm tracks bright primaries in SDR and peaks in HDR without channel-crossing kinks
        if (hrol > 0.0)
            w *= 1.0 - hrol * smoothstep(0.40, 1.15, cMax * sqrt(sqrt(sqrt(dot(u4, u4)))));

        if (w > 0.0)
        {
            changed = true;
            // Quadratic opponent saturation s2 stays smooth across neutral and channel boundaries; dot(u, u) is at least 1
            float3 d = u - u.gbr;
            float s2 = saturate(0.5 * dot(d, d) * rcp(u2.r + u2.g + u2.b));
            float3 outColor;
            float lift = 0.0;

            if (rawAmt > 0.0)
            {
                float3 cRel = saturate(u * rcp(l4));
                float sep2 = sep * sep;
                float sEff = s2 * (1.0 + sep2 * (-0.20 + 0.70 * s2));
                outColor = color * rcp(1.0 + sEff * ((1.00 + 0.30 * sep + 0.55 * sep2) + 2.15 * sep * (1.0 - cRel)) * rawAmt);
                float powK = 1.35 * sep2;
                if (powK > 0.0)
                    outColor *= SafePow(cRel, powK * rawAmt * sEff);
            }
            else
            {
                float kLift = (1.00 + 0.85 * sep) * s2 * (-rawAmt);
                lift = kLift * rcp(1.0 + kLift);
                // 3^(-1/4) normalizes the L4 norm so neutral tones map to their exact value
                float level = cMax * l4 * 0.7598356856515925;
                outColor = lerp(color, float3(level, level, level), lift);
            }

            float3 resWork = lerp(color, outColor, w);
#if SD_IS_HDR
            // Scale wide-gamut negative BT.709 channels inward to stay inside BT.2020 gamut
            float3 outPos = SrgbToLinear(resWork);
            float3 posIn = max(inputCol, 0.0);
            float negScale = (rawAmt > 0.0)
                ? (outPos.r + outPos.g + outPos.b) * rcp(max(posIn.r + posIn.g + posIn.b, 1e-30))
                : (1.0 - w * lift);
            result = outPos + neg * negScale;
#else
            float negScale = (rawAmt > 0.0)
                ? lerp(1.0, (outColor.r + outColor.g + outColor.b) * rcp(color.r + color.g + color.b), w)
                : (1.0 - w * lift);
            result = resWork + neg * negScale;
#endif
        }
    }

    return result;
}

// Isotropic 13-tap RGB guided filter
float3 EvalLocalWgf(sampler sWork, float2 uv, float3 iEval, float4 cI, float4 cPW, float2 radUv, bool isPos, bool checkHull, out float hullW, out bool isZero)
{
    static const float3 cRing[12] = {
        float3( 0.4500000,  0.0000000, 0.8), float3( 0.0000000,  0.4500000, 0.8),
        float3(-0.4500000,  0.0000000, 0.8), float3( 0.0000000, -0.4500000, 0.8),
        float3( 0.9238795,  0.3826834, 0.7), float3( 0.3826834,  0.9238795, 0.7),
        float3(-0.3826834,  0.9238795, 0.7), float3(-0.9238795,  0.3826834, 0.7),
        float3(-0.9238795, -0.3826834, 0.7), float3(-0.3826834, -0.9238795, 0.7),
        float3( 0.3826834, -0.9238795, 0.7), float3( 0.9238795, -0.3826834, 0.7)
    };

    // Moments are centered at (cI, cPW) so the center tap contributes 0 and high-nit HDR keeps full fp32 precision
    float sumW = 0.5 * cPW.a;
    float3 sI = 0.0, sP = 0.0;
    float3 sII_d = 0.0, sII_o = 0.0;
    float3 sIP0 = 0.0, sIP1 = 0.0, sIP2 = 0.0;
    float3 minP = cPW.rgb, maxP = cPW.rgb;
    float3 maxDrop = isPos
        ? ((cI.rgb > 1e-4) ? saturate(-cPW.rgb * rcp(max(cI.rgb, 1e-4))) : float3(0.0, 0.0, 0.0))
        : float3(0.0, 0.0, 0.0);
    float maxNbrL = -65504.0;

    [loop]
    for (int i = 0; i < 12; ++i)
    {
        float2 suv = uv + cRing[i].xy * radUv;
        float4 ik4 = tex2Dlod(sSD_SubSat_I, float4(suv, 0.0, 0.0));
        float4 pw = tex2Dlod(sWork, float4(suv, 0.0, 0.0));
        float3 Ik = ik4.rgb, Pk = pw.rgb;
        float3 d = Ik - cI.rgb, dp = Pk - cPW.rgb;
        float w = cRing[i].z * pw.a;

        minP = min(minP, Pk);
        maxP = max(maxP, Pk);
        if (isPos)
            maxDrop = max(maxDrop, (Ik > 1e-4) ? saturate(-Pk * rcp(max(Ik, 1e-4))) : float3(0.0, 0.0, 0.0));
        if (checkHull)
            maxNbrL = max(maxNbrL, ik4.a);

        sumW += w;
        sI += d * w;
        sP += dp * w;
        sII_d += (d * d) * w;
        sII_o += float3(d.r * d.g, d.r * d.b, d.g * d.b) * w;
        sIP0 += (d.r * w) * dp;
        sIP1 += (d.g * w) * dp;
        sIP2 += (d.b * w) * dp;
    }

    float invW = rcp(max(sumW, 1e-12));
    float3 mI = sI * invW;
    float3 mP = sP * invW;
    float3 absMI = cI.rgb + mI;
    float3 cd = sII_d * invW - mI * mI + 1e-3 * max(dot(absMI, absMI), 0.02);
    float3 co = sII_o * invW - float3(mI.r * mI.g, mI.r * mI.b, mI.g * mI.b);

    float3 ir = float3(cd.y * cd.z - co.z * co.z, co.y * co.z - co.x * cd.z, co.x * co.z - co.y * cd.y);
    float3 ig = float3(ir.y, cd.x * cd.z - co.y * co.y, co.x * co.y - cd.x * co.z);
    float3 ib = float3(ir.z, ig.z, cd.x * cd.y - co.x * co.x);
    float invDet = rcp(max(dot(float3(cd.x, co.x, co.y), ir), 1e-18));

    float3 dI = (iEval - cI.rgb) - mI;
    float3 k = float3(dot(ir, dI), dot(ig, dI), dot(ib, dI)) * invDet;
    float3 outP = cPW.rgb + mP + (sIP0 * k.r + sIP1 * k.g + sIP2 * k.b) * invW - dot(mI, k) * mP;

    // Clamp to neighbor residual span and physical per-channel gain floor so rank-1 edges cannot overshoot
    outP = clamp(outP, minP, maxP);
    if (isPos)
        outP = (iEval >= 0.0) ? max(outP, -maxDrop * max(iEval, 0.0)) : outP;

    hullW = 1.0;
    if (checkHull)
    {
        float lEv = LinLuma(iEval);
        hullW = smoothstep(0.08, 0.01, max(lEv - maxNbrL, 0.0) * rcp(max(lEv, 1e-4)));
    }
    isZero = Max3(max(abs(minP), abs(maxP))) <= 1e-6;
    return outP;
}

float4 RefineWgfPass(sampler sWork, float2 uv, float radBase, bool markZero)
{
    float4 prev = tex2Dlod(sWork, float4(uv, 0.0, 0.0));
    float4 res = prev;

    [branch]
    if (prev.a <= 0.98)
    {
        bool isPos = SanitizeFinite(cAmount, -65504.0, 65504.0) > 0.0;
        float4 cI = tex2Dlod(sSD_SubSat_I, float4(uv, 0.0, 0.0));
        float2 radUv = (radBase * max((float)(BUFFER_HEIGHT) * (1.0 / 1080.0), 1.0)) * float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);

        float hullUnused;
        bool isZero;
        float3 dGf = EvalLocalWgf(sWork, uv, cI.rgb, cI, prev, radUv, isPos, false, hullUnused, isZero);
        float3 dNew = isPos ? ((cI.rgb >= 0.0) ? min(prev.rgb, dGf) : max(prev.rgb, dGf)) : max(prev.rgb, dGf);
        float drop = LinLuma(max(isPos ? (prev.rgb - dNew) : (dNew - prev.rgb), 0.0));

        // Multiplicative IRLS down-weights pixels whose halo dropped so wider passes lock onto pure endpoints
        float relDrop = drop * rcp(max(LinLuma(max(cI.rgb, 0.0)), 0.05));
        res = (markZero && isZero)
            ? float4(0.0, 0.0, 0.0, 1.0)
            : float4(dNew, prev.a * rcp(1.0 + 100.0 * relDrop * relDrop + 20.0 * relDrop));
    }

    return res;
}

// Push triangle off-screen in NDC to skip helper passes when cAmount is zero
void VS_SD_SubSat_RT(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    if (!(cAmount != 0.0))
        position = float4(2.0, 2.0, 0.0, 1.0);
}

void PS_SD_SubSat_Prepass(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 outWork : SV_Target0, out float4 outLin : SV_Target1)
{
    float rawAmt = SanitizeFinite(cAmount, -65504.0, 65504.0);
    float sep = SanitizeFinite(cSeparation, 0.0, 1.0);
    float deep = 1.0 - SanitizeFinite(cRange, 0.0, 1.0);
    float hrol = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);

    float3 safeSrc = SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(texcoord, 0.0, 0.0)).rgb, -65504.0, 65504.0);
    float3 lin = ToEdgeLin(safeSrc);
    bool dummy;
#if SD_IS_HDR
    float3 d0 = ApplySubSatCore(lin, rawAmt, sep, deep, hrol, dummy) - lin;
#else
    float3 d0 = ToEdgeLin(ApplySubSatCore(safeSrc, rawAmt, sep, deep, hrol, dummy)) - lin;
#endif

    // Two-stride flatness prior gives weight 1 on color plateaus and near 0 on blur transition slopes
    float2 st = float2(SD_SUBSAT_SCALE * BUFFER_RCP_WIDTH, SD_SUBSAT_SCALE * BUFFER_RCP_HEIGHT);
    float3 nL = FetchLin(texcoord - float2(st.x, 0.0));
    float3 nR = FetchLin(texcoord + float2(st.x, 0.0));
    float3 nU = FetchLin(texcoord - float2(0.0, st.y));
    float3 nD = FetchLin(texcoord + float2(0.0, st.y));
    float3 gH = nR - nL;
    float3 gV = nD - nU;
    float g2 = 0.25 * (dot(gH, gH) + dot(gV, gV));

    float3 m5 = 0.2 * (lin + nL + nR + nU + nD);
    float v5 = max(0.2 * (dot(lin, lin) + dot(nL, nL) + dot(nR, nR) + dot(nU, nU) + dot(nD, nD)) - dot(m5, m5), 0.0);

    float3 wL = FetchLin(texcoord - float2(3.0 * st.x, 0.0));
    float3 wR = FetchLin(texcoord + float2(3.0 * st.x, 0.0));
    float3 wU = FetchLin(texcoord - float2(0.0, 3.0 * st.y));
    float3 wD = FetchLin(texcoord + float2(0.0, 3.0 * st.y));
    float3 wH = wR - wL;
    float3 wV = wD - wU;
    float g2w = 0.25 * (dot(wH, wH) + dot(wV, wV));

    // Purely achromatic neighborhoods have zero residual everywhere, so skip refine and full-res WGF on neutral contours
    float3 ch = max(abs(lin - lin.gbr), max(
        max(max(abs(nL - nL.gbr), abs(nR - nR.gbr)), max(abs(nU - nU.gbr), abs(nD - nD.gbr))),
        max(max(abs(wL - wL.gbr), abs(wR - wR.gbr)), max(abs(wU - wU.gbr), abs(wD - wD.gbr)))));
    float wFlat = (Max3(ch) <= 1e-5 * max(Max3(abs(m5)), 1.0))
        ? 1.0
        : rcp(1.0 + 25.0 * (g2 + 0.5 * g2w) * rcp(v5 + 0.01 * max(dot(lin, lin), 0.02)));
    outWork = float4(d0, wFlat);
    outLin = float4(lin, LinLuma(lin));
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
    float deep = 1.0 - SanitizeFinite(cRange, 0.0, 1.0);
    float hrol = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);

    float3 lin = ToEdgeLin(safeSrc);
    bool ptChanged;
#if SD_IS_HDR
    float3 oPtLin = ApplySubSatCore(lin, rawAmt, sep, deep, hrol, ptChanged);
    float3 d0 = oPtLin - lin;
#else
    float3 outPt = ApplySubSatCore(safeSrc, rawAmt, sep, deep, hrol, ptChanged);
    float3 d0 = ToEdgeLin(outPt) - lin;
#endif

    // Flat interiors with untouched weights skip the full-res guided pass and return pointwise output bit-exact
    float4 ref = tex2Dlod(sSD_SubSat_B, float4(texcoord, 0.0, 0.0));
    [branch]
    if (ref.a < 0.96 || Max3(abs(ref.rgb - d0)) > 1e-4)
    {
        float4 cI = tex2Dlod(sSD_SubSat_I, float4(texcoord, 0.0, 0.0));
        float2 radUv = (2.0 * SD_SUBSAT_SCALE) * float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
        float hullW;
        bool zeroUnused;
        float3 dFin = EvalLocalWgf(sSD_SubSat_B, texcoord, lin, cI, ref, radUv, rawAmt > 0.0, true, hullW, zeroUnused);
        float3 dCand;

        if (rawAmt > 0.0)
        {
            dCand = (lin >= 0.0) ? min(d0, dFin) : max(d0, dFin);
#if SD_IS_HDR
            // Scale wide-gamut negative BT.709 channels proportionally to stay inside BT.2020 gamut
            float3 posLin = max(lin, 0.0);
            float3 candPos = max(posLin + ((lin >= 0.0) ? dCand : float3(0.0, 0.0, 0.0)), 0.0);
            float negScale = (candPos.r + candPos.g + candPos.b) * rcp(max(posLin.r + posLin.g + posLin.b, 1e-30));
            dCand = (candPos + min(lin, 0.0) * negScale) - lin;
#endif
        }
        else
        {
            dCand = max(d0, dFin);
        }

        float3 dOut = lerp(d0, dCand, hullW);
        if (Max3(abs(dOut - d0)) > 1e-7)
        {
#if SD_IS_HDR
            oPtLin = lin + dOut;
            ptChanged = true;
#else
            outPt = FromEdgeLin(lin + dOut);
#endif
        }
    }

#if SD_IS_HDR
    return float4(ptChanged ? FromLinear709(oPtLin) : safeSrc, src.a);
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
