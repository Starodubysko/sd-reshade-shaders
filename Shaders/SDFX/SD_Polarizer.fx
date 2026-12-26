// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform float cAmount <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Sets polarization strength.\nCtrl+Click to enter values greater than 1.";
> = 0.50;

uniform float cWarmProtect <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Warm Protect";
    ui_tooltip = "Protects red, orange and warm surfaces from polarization.";
> = 0.70;

uniform float cHighlightRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Highlight Rolloff";
    ui_tooltip = "Reduces the effect on bright peaks and HDR highlights.";
> = 0.00;

uniform float cShadowRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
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
    #define SD_POLARIZER_SCALE 2
#else
    #define SD_POLARIZER_SCALE 4
#endif

#define SD_POLARIZER_WORK_W ((BUFFER_WIDTH  + SD_POLARIZER_SCALE - 1) / SD_POLARIZER_SCALE)
#define SD_POLARIZER_WORK_H ((BUFFER_HEIGHT + SD_POLARIZER_SCALE - 1) / SD_POLARIZER_SCALE)

texture SD_Polarizer_TexA < pooled = true; > { Width = SD_POLARIZER_WORK_W; Height = SD_POLARIZER_WORK_H; Format = RGBA16F; };
texture SD_Polarizer_TexB < pooled = true; > { Width = SD_POLARIZER_WORK_W; Height = SD_POLARIZER_WORK_H; Format = RGBA16F; };
texture SD_Polarizer_TexI < pooled = true; > { Width = SD_POLARIZER_WORK_W; Height = SD_POLARIZER_WORK_H; Format = RGBA16F; };
sampler sSD_Polarizer_A { Texture = SD_Polarizer_TexA; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Polarizer_B { Texture = SD_Polarizer_TexB; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Polarizer_I { Texture = SD_Polarizer_TexI; AddressU = CLAMP; AddressV = CLAMP; };

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }
float Min3(float3 c) { return min(c.r, min(c.g, c.b)); }

#if SD_IS_HDR
// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float3 SafePow(float3 x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : float3(0.0, 0.0, 0.0); }
#endif

#if BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4
// Convert to BT.709 so in-gamut primaries keep a zero minimum channel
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

#if SD_IS_HDR
// Shrink negative BT.709 excursions at least as fast as the most attenuated positive channel to stay inside BT.2020
float3 ScaleWideGamutNeg(float3 posIn, float3 outPos, float3 neg)
{
    float3 posRatio = (posIn > 1e-12) ? (outPos * rcp(max(posIn, 1e-12))) : float3(1.0, 1.0, 1.0);
    return outPos + neg * Min3(posRatio);
}
#endif

// HDR passes BT.709 linear in and out while SDR stays in signal space
float3 ApplyPolarizerCore(float3 inputCol, float amt, float warmProt, float hr, float sr, out bool changed)
{
    changed = false;
    float3 result = inputCol;
#if SD_IS_HDR
    float3 work = LinearToSrgb(inputCol);
#else
    float3 work = inputCol;
#endif
    float cMax = Max3(work);
    float cMin = Min3(work);
    float chroma = cMax - cMin;

    if (chroma > 1e-5 * cMax && cMin > 1e-7 && cMax > 0.25 * sr)
    {
        float rcpMax = rcp(max(cMax, 1e-7));
        float rcpChroma = rcp(max(chroma, 1e-12));
        float sat = chroma * rcpMax;
        float veil = cMin * rcpMax;

        // Attenuate red-dominant hues by cWarmProtect to protect warm surfaces and lighting
        float rw = saturate((work.r - 0.5 * (work.g + work.b)) * rcpChroma);
        float wSpec = 1.0 - warmProt * (rw * rw * (3.0 - 2.0 * rw));

        float s2 = sat * sat;
        // Cubic-rational saturation gate (0.42^2) keeps near-neutrals clean without amplifying 8-bit pastel banding
        float shadowW = smoothstep(0.25 * sr, 0.30 + 0.45 * sr, cMax);
#if SD_IS_HDR
        float hlW = 1.0 - hr * smoothstep(0.60, 1.25, cMax);
#else
        float hlW = 1.0 - hr * smoothstep(0.50, 1.00, cMax);
#endif
        float gate = (s2 * sat * rcp(s2 + 0.1764)) * veil * wSpec * shadowW * hlW;

        if (gate > 0.0)
        {
            changed = true;
            float2 x = float2(3.10, 5.12) * (amt * gate);
            float2 d = x * rcp(1.0 + x);

            // Weight channels from 0 at max to 1 at min so polarization removes white veil most from weaker channels
            float3 invT = (cMax - work) * rcpChroma;
            float3 outWork = work - cMin * (d.x + (d.y - d.x) * invT);
#if SD_IS_HDR
            result = min(SrgbToLinear(outWork), inputCol);
#else
            result = outWork;
#endif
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
        float3 Ik = tex2Dlod(sSD_Polarizer_I, float4(suv, 0.0, 0.0)).rgb;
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
            float3 Ik = tex2Dlod(sSD_Polarizer_I, float4(suv, 0.0, 0.0)).rgb;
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
        outP = clamp(outP, minOut - iEval, maxOut - iEval);
        outP = clamp(outP, min(minP, 0.0), min(maxP, 0.0));
        outP = (iEval >= 0.0) ? max(outP, -maxDrop * iEval) : outP;

        isZero = Min3(minP) >= -1e-6;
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
        float3 cI = tex2Dlod(sSD_Polarizer_I, float4(uv, 0.0, 0.0)).rgb;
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

// Positive ternary forces FXC strict lt so zero, negative and NaN cAmount all cull helper passes
void VS_SD_Polarizer_RT(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    position = (cAmount > 0.0) ? position : float4(2.0, 2.0, 0.0, 1.0);
}

void PS_SD_Polarizer_Prepass(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 outWork : SV_Target0, out float4 outLin : SV_Target1)
{
    float amt = SanitizeFinite(cAmount, 0.0, 65504.0);
    float warmProt = SanitizeFinite(cWarmProtect, 0.0, 1.0);
    float hr = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float sr = SanitizeFinite(cShadowRolloff, 0.0, 1.0);
    float2 rcpSize = float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
    float resScale = max((float)(BUFFER_HEIGHT) * (1.0 / 1080.0), 1.0);

#if SD_POLARIZER_SCALE == 4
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
    float3 d0 = ApplyPolarizerCore(lin, amt, warmProt, hr, sr, dummy) - lin;
#else
    float3 d0 = ToEdgeLin(ApplyPolarizerCore(safeSrc, amt, warmProt, hr, sr, dummy)) - lin;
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

float4 PS_SD_Polarizer_Refine1(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target { return RefineWgfPass(sSD_Polarizer_A, texcoord, 5.0, false); }
float4 PS_SD_Polarizer_Refine2(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target { return RefineWgfPass(sSD_Polarizer_B, texcoord, 11.0, false); }
float4 PS_SD_Polarizer_Refine3(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target { return RefineWgfPass(sSD_Polarizer_A, texcoord, 20.0, true); }

float4 PS_SD_Polarizer(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float amt = SanitizeFinite(cAmount, 0.0, 65504.0);

    [branch]
    if (amt <= 0.0)
        return src;

    float3 safeSrc = SanitizeFinite(src.rgb, -65504.0, 65504.0);
    float warmProt = SanitizeFinite(cWarmProtect, 0.0, 1.0);
    float hr = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float sr = SanitizeFinite(cShadowRolloff, 0.0, 1.0);

    float3 lin = ToEdgeLin(safeSrc);
    bool ptChanged;
#if SD_IS_HDR
    float3 oPtLin = ApplyPolarizerCore(lin, amt, warmProt, hr, sr, ptChanged);
    float3 d0 = oPtLin - lin;
#else
    float3 outPt = ApplyPolarizerCore(safeSrc, amt, warmProt, hr, sr, ptChanged);
    float3 d0 = ToEdgeLin(outPt) - lin;
#endif

    // Flat interiors with untouched weights skip the full-res guided pass and return pointwise output bit-exact
    float4 ref = tex2Dlod(sSD_Polarizer_B, float4(texcoord, 0.0, 0.0));
    [branch]
    if (ref.a < 0.96 || Max3(abs(ref.rgb - d0)) > max(1e-4, 2e-3 * Max3(abs(d0))))
    {
        float3 cI = tex2Dlod(sSD_Polarizer_I, float4(texcoord, 0.0, 0.0)).rgb;
        float resScale = max((float)(BUFFER_HEIGHT) * (1.0 / 1080.0), 1.0);
        float2 radUv = (4.0 * resScale) * float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
        float hullW;
        bool zeroUnused;
        float3 dFin = EvalLocalWgf(sSD_Polarizer_B, texcoord, lin, cI, ref, radUv, true, hullW, zeroUnused);
        float3 dDelta = (dFin - d0) * hullW;
        if (Max3(abs(dDelta)) > 1e-7)
        {
#if SD_IS_HDR
            oPtLin += dDelta;
            if (Min3(lin) < 0.0)
                oPtLin = ScaleWideGamutNeg(max(lin, 0.0), max(oPtLin, 0.0), min(lin, 0.0));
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

technique SD_Polarizer <
    ui_label = "SD Polarizer";
    ui_tooltip = "Darkens and saturates washed-out colors while keeping hues and neutral tones unchanged.";
>
{
    pass Prepass
    {
        VertexShader = VS_SD_Polarizer_RT;
        PixelShader = PS_SD_Polarizer_Prepass;
        RenderTarget0 = SD_Polarizer_TexA;
        RenderTarget1 = SD_Polarizer_TexI;
    }
    pass Refine1
    {
        VertexShader = VS_SD_Polarizer_RT;
        PixelShader = PS_SD_Polarizer_Refine1;
        RenderTarget = SD_Polarizer_TexB;
    }
    pass Refine2
    {
        VertexShader = VS_SD_Polarizer_RT;
        PixelShader = PS_SD_Polarizer_Refine2;
        RenderTarget = SD_Polarizer_TexA;
    }
    pass Refine3
    {
        VertexShader = VS_SD_Polarizer_RT;
        PixelShader = PS_SD_Polarizer_Refine3;
        RenderTarget = SD_Polarizer_TexB;
    }
    pass Apply
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Polarizer;
    }
}
