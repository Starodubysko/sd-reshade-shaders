// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform float cAmount <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Sets cast removal strength.\nCtrl+Click to enter values greater than 1.";
> = 0.50;

uniform float3 cCastColor <
    ui_type = "color";
    ui_label = "Cast Color";
    ui_tooltip = "Follows the scene automatically when set to any gray.\nPick even a subtle tint color to neutralize that cast manually.";
> = float3(0.50, 0.50, 0.50);

uniform float cHighlightRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Highlight Rolloff";
    ui_tooltip = "Reduces cast removal on bright peaks and HDR highlights.";
> = 0.00;

uniform float cShadowRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Shadow Rolloff";
    ui_tooltip = "Reduces cast removal in shadows.";
> = 0.00;

uniform bool cFreezeCast <
    ui_label = "Freeze Cast";
    ui_tooltip = "Holds the current automatic cast estimate across camera moves.";
> = false;

uniform float uFrametime < source = "frametime"; >;
uniform int uFramecount < source = "framecount"; >;
uniform bool uScreenshot < source = "screenshot"; >;

#define SD_IS_HDR (BUFFER_COLOR_SPACE == 2 || BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4)

// Target nits for scRGB and HDR10 (ITU-R BT.2408 default)
#if BUFFER_COLOR_SPACE == 2 || BUFFER_COLOR_SPACE == 3
    #if !defined(SD_REFERENCE_WHITE)
        #define SD_REFERENCE_WHITE 203.0
    #endif
#endif

// Pooled analysis pyramid: 64x64 denoised chromaticity cells, 8x8 region seeds and refined covariance stats
texture SD_Neutralize_TexCell64 < pooled = true; > { Width = 64; Height = 64; Format = RGBA16F; };
texture SD_Neutralize_TexM64 < pooled = true; > { Width = 64; Height = 64; Format = RGBA16F; };
texture SD_Neutralize_TexM8 < pooled = true; > { Width = 8; Height = 8; Format = RGBA16F; };
texture SD_Neutralize_TexSeed1 < pooled = true; > { Width = 1; Height = 1; Format = RGBA32F; };

texture SD_Neutralize_TexRef64_0 < pooled = true; > { Width = 64; Height = 64; Format = RGBA16F; };
texture SD_Neutralize_TexRef64_1 < pooled = true; > { Width = 64; Height = 64; Format = RGBA16F; };
texture SD_Neutralize_TexRef64_2 < pooled = true; > { Width = 64; Height = 64; Format = RG16F; };

texture SD_Neutralize_TexRef8_0 < pooled = true; > { Width = 8; Height = 8; Format = RGBA16F; };
texture SD_Neutralize_TexRef8_1 < pooled = true; > { Width = 8; Height = 8; Format = RGBA16F; };
texture SD_Neutralize_TexRef8_2 < pooled = true; > { Width = 8; Height = 8; Format = RG16F; };

texture SD_Neutralize_TexRef1_0 < pooled = true; > { Width = 1; Height = 1; Format = RGBA16F; };
texture SD_Neutralize_TexRef1_1 < pooled = true; > { Width = 1; Height = 1; Format = RGBA16F; };
texture SD_Neutralize_TexRef1_2 < pooled = true; > { Width = 1; Height = 1; Format = RG16F; };

texture SD_Neutralize_TexStateA { Width = 5; Height = 1; Format = RGBA32F; };
texture SD_Neutralize_TexStateB { Width = 5; Height = 1; Format = RGBA32F; };

sampler sSD_Neutralize_Cell64 { Texture = SD_Neutralize_TexCell64; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Neutralize_M64 { Texture = SD_Neutralize_TexM64; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Neutralize_M8 { Texture = SD_Neutralize_TexM8; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Neutralize_Seed1 { Texture = SD_Neutralize_TexSeed1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

sampler sSD_Neutralize_Ref64_0 { Texture = SD_Neutralize_TexRef64_0; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Neutralize_Ref64_1 { Texture = SD_Neutralize_TexRef64_1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Neutralize_Ref64_2 { Texture = SD_Neutralize_TexRef64_2; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };

sampler sSD_Neutralize_Ref8_0 { Texture = SD_Neutralize_TexRef8_0; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Neutralize_Ref8_1 { Texture = SD_Neutralize_TexRef8_1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Neutralize_Ref8_2 { Texture = SD_Neutralize_TexRef8_2; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };

sampler sSD_Neutralize_Ref1_0 { Texture = SD_Neutralize_TexRef1_0; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Neutralize_Ref1_1 { Texture = SD_Neutralize_TexRef1_1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Neutralize_Ref1_2 { Texture = SD_Neutralize_TexRef1_2; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

sampler sSD_Neutralize_StateA { Texture = SD_Neutralize_TexStateA; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Neutralize_StateB { Texture = SD_Neutralize_TexStateB; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }
float Min3(float3 c) { return min(c.r, min(c.g, c.b)); }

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
#endif

#if SD_IS_HDR
float3 Bt2020ToBt709(float3 c)
{
    return float3(dot(c, float3( 1.6604910, -0.5876411, -0.0728499)),
                  dot(c, float3(-0.1245505,  1.1328999, -0.0083494)),
                  dot(c, float3(-0.0181508, -0.1005789,  1.1187297)));
}
#endif

// Sign-preserving slope-matched sRGB transfer avoids the IEC shadow slope kink
float3 SrgbToLinear(float3 v)
{
    float3 a = abs(v);
    return (v >= 0.0 ? float3(1.0, 1.0, 1.0) : float3(-1.0, -1.0, -1.0)) * (a <= 0.039285714
        ? a * (1.0 / 12.9232102)
        : SafePow((a + 0.055) / 1.055, 2.4));
}

#if !SD_IS_HDR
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

#if BUFFER_COLOR_SPACE != 2
float WorkLuma(float3 c)
{
#if SD_IS_HDR
    return dot(c, float3(0.2627, 0.6780, 0.0593));
#else
    return dot(c, float3(0.2126, 0.7152, 0.0722));
#endif
}
#endif

// Smooth C2 algebraic knee bounded strictly below knee plus span
float C2Knee(float x, float knee, float span)
{
    float over = max(x - knee, 0.0);
    float t = min(over * rcp(max(span, 1e-30)), 1e8);
    return (over > 0.0) ? (knee + span * (t * rsqrt(1.0 + t * t))) : x;
}

float3 ToBt709(float3 c)
{
#if SD_IS_HDR
    return Bt2020ToBt709(c);
#else
    return c;
#endif
}

// Three-fold symmetric orthonormal log-BT.709 chromaticity: multiplicative casts act as pure 2D translations
float2 Lin709ToUv(float3 c)
{
    float3 l = log(max(c, 1e-6));
    return float2((l.r - l.g) * 0.7071067812, (l.r + l.g - 2.0 * l.b) * 0.4082482905);
}

float CastColorSat(float3 castRgb)
{
    float3 k = SanitizeFinite(castRgb, 0.0, 1.0);
    float mx = Max3(k);
    return (mx > 1e-6) ? ((mx - Min3(k)) / max(mx, 1e-6)) : 0.0;
}

float2 CastColorUv(float3 castRgb)
{
    float2 res = float2(0.0, 0.0);
    float3 lin = max(SrgbToLinear(SanitizeFinite(castRgb, 0.0, 1.0)), 0.0);
    float mx = Max3(lin);
    if (mx > 1e-6)
    {
        // Lift near-zero channels smoothly so saturated manual picks stay finite and bounded
        float2 uv = Lin709ToUv(max(lin, 0.04 * mx));
        float r = sqrt(dot(uv, uv));
        float rSafe = C2Knee(r, 0.65, 0.35);
        res = (r > 1e-7) ? (uv * (rSafe * rcp(max(r, 1e-7)))) : float2(0.0, 0.0);
    }
    return res;
}

// Exact CAT16 chromatic adaptation rows in working RGB (BT.709 in SDR, BT.2020 in HDR) with D65 white normalized to unit luma
void BuildCat16Matrix(float2 uv, float effAmt, out float3 row0, out float3 row1, out float3 row2)
{
    const float3 F709_0 = float3(0.3103371, 0.6174493, 0.0722136);
    const float3 F709_1 = float3(0.1512899, 0.7647278, 0.0839823);
    const float3 F709_2 = float3(0.0257851, 0.1362905, 0.8379245);

    const float3 I709_0 = float3( 5.3137695, -4.2853241, -0.0284454);
    const float3 I709_1 = float3(-1.0520844,  2.1798979, -0.1278135);
    const float3 I709_2 = float3( 0.0076057, -0.2226953,  1.2150895);

    float3 logW = float3(
         uv.x * 0.7071067812 + uv.y * 0.4082482905,
        -uv.x * 0.7071067812 + uv.y * 0.4082482905,
        -2.0 * uv.y * 0.4082482905);
    float3 w709 = exp(clamp(logW, -2.5, 2.5));
    float3 wLms = max(float3(dot(F709_0, w709), dot(F709_1, w709), dot(F709_2, w709)), 1e-5);

    float3 gLms = exp(-effAmt * log(wLms));
    float3 adaptedW = wLms * gLms;
    float3 outW709 = float3(dot(I709_0, adaptedW), dot(I709_1, adaptedW), dot(I709_2, adaptedW));
    float yIn = dot(w709, float3(0.2126, 0.7152, 0.0722));
    float yOut = max(dot(outW709, float3(0.2126, 0.7152, 0.0722)), 1e-5);
    gLms *= yIn * rcp(yOut);

#if SD_IS_HDR
    const float3 F0 = float3(0.4370975, 0.5098783, 0.0530241);
    const float3 F1 = float3(0.1544439, 0.7690091, 0.0765470);
    const float3 F2 = float3(0.0106319, 0.0549735, 0.9343946);

    const float3 I0 = float3( 2.9877756, -1.9804713, -0.0073043);
    const float3 I1 = float3(-0.6001806,  1.7058695, -0.1056889);
    const float3 I2 = float3( 0.0013147, -0.0778275,  1.0765128);
#else
    const float3 F0 = F709_0;
    const float3 F1 = F709_1;
    const float3 F2 = F709_2;

    const float3 I0 = I709_0;
    const float3 I1 = I709_1;
    const float3 I2 = I709_2;
#endif

    float3 s0 = F0 * gLms.x;
    float3 s1 = F1 * gLms.y;
    float3 s2 = F2 * gLms.z;

    row0 = I0.x * s0 + I0.y * s1 + I0.z * s2;
    row1 = I1.x * s0 + I1.y * s1 + I1.z * s2;
    row2 = I2.x * s0 + I2.y * s1 + I2.z * s2;
}

float4 SanitizeAccum4(float4 v)
{
    return float4(
        SanitizeFinite(v.x, -65504.0, 65504.0),
        SanitizeFinite(v.y, -65504.0, 65504.0),
        SanitizeFinite(v.z, -65504.0, 65504.0),
        SanitizeFinite(v.w, -65504.0, 65504.0));
}

// Sixteen bilinear taps at plus/minus 1 and plus/minus 3 source texels average an exact 8x8 block
float4 Downsample8x8(sampler s, float2 uv, float rcpSrc)
{
    const float offs[4] = { -3.0, -1.0, 1.0, 3.0 };
    float4 acc = 0.0;
    [unroll]
    for (int y = 0; y < 4; ++y)
    {
        [unroll]
        for (int x = 0; x < 4; ++x)
            acc += tex2Dlod(s, float4(uv + float2(offs[x], offs[y]) * rcpSrc, 0.0, 0.0));
    }
    return acc * (1.0 / 16.0);
}

float4 FetchM8(int idx)
{
    float ty = floor((float)idx * 0.125);
    float tx = (float)idx - ty * 8.0;
    return SanitizeAccum4(tex2Dlod(sSD_Neutralize_M8, float4((float2(tx, ty) + 0.5) * 0.125, 0.0, 0.0)));
}

// Push triangle off-screen in NDC when inactive or locked to a manual Cast Color
void VS_SD_Neutralize_Analysis(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    bool active = (cAmount > 0.0) && (CastColorSat(cCastColor) < 0.008);
    position = active ? position : float4(2.0, 2.0, 0.0, 1.0);
}

// 64x64 stratified 4x4 grid extracting locally smooth log-BT.709 chromaticity cells and validity weights
void PS_SD_Neutralize_Prepass64(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 outCell : SV_Target0, out float4 outSum : SV_Target1)
{
    const float PI = 3.1415926536;

    float2 sumUv = 0.0;
    float2 sumUv2 = 0.0;
    float sumW = 0.0;
    float2 sumDivUv = 0.0;
    float sumDivW = 0.0;

    [loop]
    for (int t = 0; t < 16; ++t)
    {
        float sy = floor((float)t * 0.25);
        float sx = (float)t - sy * 4.0;
        float2 uv = texcoord + (float2(sx, sy) - 1.5) * (1.0 / 256.0);

        float3 srcRgb = SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(uv, 0.0, 0.0)).rgb, -65504.0, 65504.0);
        float3 lin709 = ToBt709(ToLinearWork(srcRgb));

        float mn = Min3(lin709);
        float mx = Max3(lin709);
        float y = dot(max(lin709, 0.0), float3(0.2126, 0.7152, 0.0722));

        // Border taper suppresses edge HUD elements while midtone and highlight gates reject crushed blacks and clipped peaks
        float2 edge = smoothstep(0.0, 0.12, min(uv, 1.0 - uv));
        float2 sw = sin(PI * uv);
        float wSp = edge.x * edge.y * (0.55 + 0.45 * sw.x * sw.y);
        float wLo = smoothstep(0.010, 0.045, y);
        float wHi = 1.0 - smoothstep(0.85, 0.97, mx);
        float wBase = wSp * wLo * wHi;

        float wDiv = wBase * smoothstep(0.0005, 0.008, mn);
        if (wDiv > 0.0)
        {
            float2 c = clamp(Lin709ToUv(lin709), -3.0, 3.0);
            float r2 = dot(c, c);
            // Soft plausible-cast disk keeps strong casts flat while attenuating extreme primaries
            float rNorm = r2 * (1.0 / (0.85 * 0.85));
            float wPl = rcp(1.0 + rNorm * rNorm);
            float wTap = wBase * smoothstep(0.002, 0.015, mn) * wPl;

            sumUv += c * wTap;
            sumUv2 += (c * c) * wTap;
            sumW += wTap;

            sumDivUv += c * wDiv;
            sumDivW += wDiv;
        }
    }

    float2 cellUv = 0.0;
    float cellW = 0.0;
    if (sumW > 1e-6)
    {
        float invW = rcp(max(sumW, 1e-6));
        cellUv = sumUv * invW;
        float2 v2 = max(sumUv2 * invW - cellUv * cellUv, 0.0);
        float localVar = v2.x + v2.y;
        // Favor locally uniform surfaces over mixed chromatic edges (Gray-Pixel coherence)
        float coh = 0.25 + 0.75 * rcp(1.0 + localVar * 15.0);
        cellW = sumW * coh;
    }
    else if (sumDivW > 1e-6)
    {
        cellUv = sumDivUv * rcp(max(sumDivW, 1e-6));
    }

    // 16x scale keeps tiny weights well above FP16 subnormals while peaking safely at 256
    float wScaled = cellW * 16.0;
    outCell = float4(cellUv, wScaled, sumDivW * 16.0);
    outSum = float4(cellUv * wScaled, wScaled, 0.0);
}

float4 PS_SD_Neutralize_SeedDown8(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    return Downsample8x8(sSD_Neutralize_M64, texcoord, 1.0 / 64.0);
}

// 1x1 two-seed mean-shift over the 64 region tiles finds the dominant plausible cast cluster on frame 1
float4 PS_SD_Neutralize_ModeSeed(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float2 sumUv = 0.0;
    float sumW = 0.0;

    [loop]
    for (int i = 0; i < 64; ++i)
    {
        float4 m = FetchM8(i);
        if (m.z > 1e-6)
        {
            sumUv += m.xy;
            sumW += m.z;
        }
    }

    [branch]
    if (sumW <= 1e-5)
        return float4(0.0, 0.0, 0.0, 0.0);

    float2 cA = clamp(sumUv * rcp(sumW), -3.0, 3.0);
    float2 cB = float2(0.0, 0.0);
    const float INV_2H2 = 1.0 / (2.0 * 0.20 * 0.20);

    [loop]
    for (int iter = 0; iter < 4; ++iter)
    {
        float2 numA = 0.0;
        float denA = 0.0;
        float2 numB = 0.0;
        float denB = 0.0;

        [loop]
        for (int j = 0; j < 64; ++j)
        {
            float4 m = FetchM8(j);
            if (m.z > 1e-6)
            {
                float2 p = clamp(m.xy * rcp(max(m.z, 1e-6)), -3.0, 3.0);
                float2 dA = p - cA;
                float2 dB = p - cB;
                float wA = m.z * exp(-dot(dA, dA) * INV_2H2);
                float wB = m.z * exp(-dot(dB, dB) * INV_2H2);
                numA += p * wA;
                denA += wA;
                numB += p * wB;
                denB += wB;
            }
        }

        if (denA > 1e-6)
            cA = numA * rcp(max(denA, 1e-6));
        if (denB > 1e-6)
            cB = numB * rcp(max(denB, 1e-6));
    }

    float massA = 0.0;
    float massB = 0.0;
    [loop]
    for (int k = 0; k < 64; ++k)
    {
        float4 m = FetchM8(k);
        if (m.z > 1e-6)
        {
            float2 p = clamp(m.xy * rcp(max(m.z, 1e-6)), -3.0, 3.0);
            float2 dA = p - cA;
            float2 dB = p - cB;
            massA += m.z * exp(-dot(dA, dA) * INV_2H2);
            massB += m.z * exp(-dot(dB, dB) * INV_2H2);
        }
    }

    float rA = dot(cA, cA) * (1.0 / (0.72 * 0.72));
    float rB = dot(cB, cB) * (1.0 / (0.72 * 0.72));
    float scoreA = massA * rcp(1.0 + rA * rA);
    float scoreB = massB * rcp(1.0 + rB * rB);

    // Mild neutral-anchor preference prevents a large vivid wall from overriding neutral scene surfaces
    float2 best = (scoreB * 1.15 >= scoreA) ? cB : cA;
    return float4(best, 1.0, sumW);
}

// 64x64 refinement pass sharpens the mode at full tile resolution and gathers 2D chromaticity covariance
void PS_SD_Neutralize_Refine64(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 rt0 : SV_Target0, out float4 rt1 : SV_Target1, out float2 rt2 : SV_Target2)
{
    float4 seed = SanitizeAccum4(tex2Dlod(sSD_Neutralize_Seed1, float4(0.5, 0.5, 0.0, 0.0)));
    float4 cell = SanitizeAccum4(tex2Dlod(sSD_Neutralize_Cell64, float4(texcoord, 0.0, 0.0)));

    float2 seedUv = clamp(seed.xy, -3.0, 3.0);
    float2 p = clamp(cell.xy, -3.0, 3.0);
    float wCell = max(cell.z, 0.0);
    float wDiv = max(cell.w, 0.0);

    float2 d = p - seedUv;
    float wk = wCell * exp(-dot(d, d) * (1.0 / (2.0 * 0.16 * 0.16)));

    rt0 = float4(p * wk, wk, wCell);
    rt1 = float4(d.x * d.x * wDiv, d.y * d.y * wDiv, d.x * d.y * wDiv, wDiv);
    rt2 = d * wDiv;
}

void PS_SD_Neutralize_RefDown8(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 rt0 : SV_Target0, out float4 rt1 : SV_Target1, out float2 rt2 : SV_Target2)
{
    rt0 = Downsample8x8(sSD_Neutralize_Ref64_0, texcoord, 1.0 / 64.0);
    rt1 = Downsample8x8(sSD_Neutralize_Ref64_1, texcoord, 1.0 / 64.0);
    rt2 = Downsample8x8(sSD_Neutralize_Ref64_2, texcoord, 1.0 / 64.0).xy;
}

void PS_SD_Neutralize_RefDown1(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 rt0 : SV_Target0, out float4 rt1 : SV_Target1, out float2 rt2 : SV_Target2)
{
    rt0 = Downsample8x8(sSD_Neutralize_Ref8_0, texcoord, 1.0 / 8.0);
    rt1 = Downsample8x8(sSD_Neutralize_Ref8_1, texcoord, 1.0 / 8.0);
    rt2 = Downsample8x8(sSD_Neutralize_Ref8_2, texcoord, 1.0 / 8.0).xy;
}

// 5x1 RGBA32F temporal state machine:
//   texel 0: (smoothU, smoothV, valid, cutPending)
//   texel 1: (rawPrevU, rawPrevV, frameMod, 0)
//   texels 2..4: resolved in TemporalCopy into 3x3 CAT16 matrix rows plus castMagSq and effAmt
float4 PS_SD_Neutralize_TemporalUpdate(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    // Clear valid flag while inactive or manually locked so resuming Auto snaps cleanly
    [branch]
    if (SanitizeFinite(cAmount, 0.0, 65504.0) <= 0.0 || CastColorSat(cCastColor) >= 0.008)
        return float4(0.0, 0.0, 0.0, 0.0);

    const float FRAME_MOD = 65536.0;

    float4 prev0 = tex2Dlod(sSD_Neutralize_StateB, float4(0.1, 0.5, 0.0, 0.0));
    float4 prev1 = tex2Dlod(sSD_Neutralize_StateB, float4(0.3, 0.5, 0.0, 0.0));

    bool prevUvValid = (prev0.x >= -2.0 && prev0.x <= 2.0) && (prev0.y >= -2.0 && prev0.y <= 2.0);
    float2 prevUv = prevUvValid ? prev0.xy : float2(0.0, 0.0);
    float prevValid = (prevUvValid && prev0.z >= 0.5 && prev0.z <= 1.5) ? 1.0 : 0.0;
    float prevCutPending = (prev0.w >= 0.5 && prev0.w <= 1.5) ? 1.0 : 0.0;

    float2 rawPrevUv = float2(SanitizeFinite(prev1.x, -2.0, 2.0), SanitizeFinite(prev1.y, -2.0, 2.0));
    float prevFrameMod = (prev1.z >= 0.0 && prev1.z <= FRAME_MOD) ? prev1.z : 0.0;

    float curFrameMod = (float)(max(uFramecount, 0) & 65535);
    float4 out0 = float4(prevUv, prevValid, prevCutPending);
    float4 out1 = float4(rawPrevUv, curFrameMod, 0.0);

    // Hold valid state during screenshot capture or when Freeze Cast is enabled
    [branch]
    if (!((uScreenshot || cFreezeCast) && prevValid >= 0.5))
    {
        float4 r0 = SanitizeAccum4(tex2Dlod(sSD_Neutralize_Ref1_0, float4(0.5, 0.5, 0.0, 0.0)));
        float4 r1 = SanitizeAccum4(tex2Dlod(sSD_Neutralize_Ref1_1, float4(0.5, 0.5, 0.0, 0.0)));
        float2 r2 = SanitizeAccum4(tex2Dlod(sSD_Neutralize_Ref1_2, float4(0.5, 0.5, 0.0, 0.0))).xy;

        float sumWk = max(r0.z, 0.0);
        float sumWCell = max(r0.w, 0.0);
        float sumWDiv = max(r1.w, 0.0);

        // Pure black or empty frames hold valid state rather than resetting to an arbitrary gain
        [branch]
        if (sumWk <= 1e-5 || sumWCell <= 1e-5 || sumWDiv <= 1e-5)
        {
            out0 = float4(prevUv, prevValid, 0.0);
            out1 = float4(rawPrevUv, curFrameMod, 0.0);
        }
        else
        {
            float2 estUv = clamp(r0.xy * rcp(sumWk), -2.0, 2.0);
            float invDiv = rcp(sumWDiv);
            float2 meanD = r2 * invDiv;

            // Exact minor eigenvalue of denoised 64x64 chromaticity covariance separates diverse worlds from single-hue scenes
            float c11 = max(r1.x * invDiv - meanD.x * meanD.x, 0.0);
            float c22 = max(r1.y * invDiv - meanD.y * meanD.y, 0.0);
            float c12 = r1.z * invDiv - meanD.x * meanD.y;
            float tr = c11 + c22;
            float det = max(c11 * c22 - c12 * c12, 0.0);
            float disc = sqrt(max(tr * tr * 0.25 - det, 0.0));
            float sMin = sqrt(max(tr * 0.5 - disc, 0.0));

            float mag = sqrt(dot(estUv, estUv));
            float gDiv = smoothstep(0.050, 0.110, sMin);
            float gMag = 1.0 - smoothstep(0.70, 1.05, mag);
            float gSup = smoothstep(0.06, 0.20, sumWk * rcp(sumWCell));
            float conf = gDiv * gMag * gSup;
            float2 curEff = estUv * conf;

            float dtMs = (uFrametime >= 0.0 && uFrametime <= 10000.0) ? uFrametime : -1.0;
            float frameGap = curFrameMod - prevFrameMod;
            if (frameGap < 0.0)
                frameGap += FRAME_MOD;

            bool histValid = (prev0.x >= -2.0 && prev0.x <= 2.0)
                && (prev0.y >= -2.0 && prev0.y <= 2.0)
                && (prev1.x >= -2.0 && prev1.x <= 2.0)
                && (prev1.y >= -2.0 && prev1.y <= 2.0);

            bool isReset = (prevValid < 0.5)
                || !histValid
                || (uFramecount <= 1)
                || (dtMs > 500.0)
                || (dtMs < 0.0)
                || (frameGap > 2.5);

            // Gate hard-cut snapping on confident diverse frames so walking past a single-hue wall uses slow EMA decay
            float2 cutDiff = curEff - rawPrevUv;
            bool bigChange = !isReset && (conf >= 0.35) && (dot(cutDiff, cutDiff) > (0.22 * 0.22));
            bool doSnap = isReset || (bigChange && prevCutPending >= 0.5);

            // Hold pre-cut state for one frame to reject single-frame flashes before snapping
            [branch]
            if (bigChange && !doSnap)
            {
                out0 = float4(prevUv, 1.0, 1.0);
                out1 = float4(rawPrevUv, curFrameMod, 0.0);
            }
            else
            {
                float2 newUv = curEff;

                if (!doSnap)
                {
                    float dtSec = clamp(dtMs * 0.001, 0.0005, 0.5);
                    float2 delta = curEff - prevUv;
                    float dist = sqrt(dot(delta, delta));
                    const float DEAD_ZONE = 0.015;

                    if (dist > DEAD_ZONE)
                    {
                        float excess = dist - DEAD_ZONE;
                        // Slow decay when momentarily facing a low-diversity wall prevents flicker in tinted games
                        float rate = lerp(1.0 / 6.0, 1.0 / 1.8, conf);
                        float alpha = 1.0 - exp(-dtSec * rate);
                        float maxStep = 0.18 * dtSec;
                        float stepLen = min(alpha * excess, maxStep);
                        newUv = prevUv + delta * (stepLen * rcp(max(dist, DEAD_ZONE)));
                    }
                    else
                    {
                        newUv = prevUv;
                    }
                }

                float2 nextRaw = (doSnap || conf >= 0.35) ? curEff : rawPrevUv;
                out0 = float4(newUv, 1.0, 0.0);
                out1 = float4(nextRaw, curFrameMod, 0.0);
            }
        }
    }

    if (texcoord.x < 0.2)
        return out0;
    if (texcoord.x < 0.4)
        return out1;
    return float4(0.0, 0.0, 0.0, 0.0);
}

// Resolves final auto/manual cast once per frame into 3x3 CAT16 rows stored in StateB texels 2..4
float4 PS_SD_Neutralize_TemporalCopy(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    if (texcoord.x < 0.4)
        return tex2Dlod(sSD_Neutralize_StateA, float4(texcoord, 0.0, 0.0));

    float rawAmt = SanitizeFinite(cAmount, 0.0, 65504.0);
    [branch]
    if (rawAmt <= 0.0)
        return float4(0.0, 0.0, 0.0, 0.0);

    // Exact linear response through 1.0 with smooth asymptotic overdrive above 1.0
    float over = max(rawAmt - 1.0, 0.0);
    float effAmt = (rawAmt <= 1.0) ? rawAmt : (1.0 + 0.50 * (over * rcp(over + 0.50)));

    float4 st0 = tex2Dlod(sSD_Neutralize_StateA, float4(0.1, 0.5, 0.0, 0.0));
    float2 autoUv = float2(SanitizeFinite(st0.x, -2.0, 2.0), SanitizeFinite(st0.y, -2.0, 2.0));

    float castSat = CastColorSat(cCastColor);
    float manualMix = smoothstep(0.002, 0.008, castSat);
    float2 finalUv = autoUv;

    [branch]
    if (manualMix > 0.0)
    {
        float2 manualUv = CastColorUv(cCastColor);
        finalUv = (manualMix < 1.0) ? lerp(autoUv, manualUv, manualMix) : manualUv;
    }

    float3 row0, row1, row2;
    BuildCat16Matrix(finalUv, effAmt, row0, row1, row2);
    float castMagSq = dot(finalUv, finalUv) * (effAmt * effAmt);

    if (texcoord.x < 0.6)
        return float4(row0, castMagSq);
    if (texcoord.x < 0.8)
        return float4(row1, effAmt);
    return float4(row2, 0.0);
}

float4 PS_SD_Neutralize(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float rawAmt = SanitizeFinite(cAmount, 0.0, 65504.0);

    [branch]
    if (rawAmt <= 0.0)
        return src;

    float3 safeSrc = SanitizeFinite(src.rgb, -65504.0, 65504.0);
    float4 m0 = tex2Dlod(sSD_Neutralize_StateB, float4(0.5, 0.5, 0.0, 0.0));
    float castMagSq = SanitizeFinite(m0.w, 0.0, 65504.0);

    [branch]
    if (castMagSq <= 1e-10)
        return float4(safeSrc, src.a);

    float3 r0 = SanitizeFinite(m0.xyz, -64.0, 64.0);
    float3 r1 = SanitizeFinite(tex2Dlod(sSD_Neutralize_StateB, float4(0.7, 0.5, 0.0, 0.0)).xyz, -64.0, 64.0);
    float3 r2 = SanitizeFinite(tex2Dlod(sSD_Neutralize_StateB, float4(0.9, 0.5, 0.0, 0.0)).xyz, -64.0, 64.0);

    float3 workLin = ToLinearWork(safeSrc);
    float3 pos = max(workLin, 0.0);
    float inMax = Max3(pos);

#if BUFFER_COLOR_SPACE == 2
    // scRGB preserves wide-gamut negative channels and HDR specular peaks linearly
    float3 outWork = float3(dot(r0, workLin), dot(r1, workLin), dot(r2, workLin));
#else
    float3 rgb = float3(dot(r0, pos), dot(r1, pos), dot(r2, pos));
    float castAct = castMagSq * rcp(castMagSq + 0.0025);

    // Smooth C2 positivity-cone compression keeps channels non-negative without hard primary clipping
    float yIn = WorkLuma(pos);
    float yOut = max(WorkLuma(rgb), 0.0);
    float inMin = Min3(pos);
    float rIn = (yIn > 1e-30) ? saturate(1.0 - inMin * rcp(max(yIn, 1e-30))) : 0.0;
    float rOut = (yOut > 1e-30) ? max(1.0 - Min3(rgb) * rcp(max(yOut, 1e-30)), 0.0) : 0.0;
    float rIn2 = rIn * rIn;
    float rIn3 = rIn2 * rIn;
    float rIn4 = rIn2 * rIn2;
    float rSpan = (1.0 - rIn) * (0.12 + 0.88 * rIn3) + 0.18 * castAct * rIn4;
    float rKnee = 1.0 - rSpan;
    float rSafe = C2Knee(rOut, rKnee, rSpan);
    float posScale = (rOut > 1e-12) ? (rSafe * rcp(max(rOut, 1e-12))) : 1.0;
    rgb = max(yOut + (rgb - yOut) * posScale, 0.0);

    // Radial ceiling knee keeps bright primaries vivid while smoothly compressing peaks in SDR, PQ and HLG
#if BUFFER_COLOR_SPACE == 3
    float peakLim = 10000.0 / max((float)(SD_REFERENCE_WHITE), 1.0);
#elif BUFFER_COLOR_SPACE == 4
    float peakLim = 1.0 / 0.265;
#else
    float peakLim = 1.0;
#endif
    float ceiling = max(peakLim, inMax);
    float peakKnee = ceiling * (1.0 - 0.12 * castAct);
    float outMax = Max3(rgb);
    [branch]
    if (outMax > peakKnee)
    {
        float span = max(ceiling - peakKnee, 1e-6);
        float tMax = C2Knee(outMax, peakKnee, span);
        float3 radRgb = rgb * (tMax * rcp(max(outMax, 1e-30)));

        // Engage white-anchor desaturation only on near-clipped neutral peaks (all channels high)
        float whiteClip = smoothstep(0.72, 0.98, inMin * rcp(ceiling));
        if (whiteClip > 0.0)
        {
            float yCap = C2Knee(yOut, peakKnee, 0.85 * span);
            float yRatio = (yOut > 1e-30) ? (yCap * rcp(max(yOut, 1e-30))) : 1.0;
            float3 wRgb = rgb * yRatio;
            float scMax = outMax * yRatio;
            float kPeak = (scMax > tMax) ? ((tMax - yCap) * rcp(max(scMax - yCap, 1e-30))) : 1.0;
            wRgb = yCap + (wRgb - yCap) * kPeak;
            rgb = lerp(radRgb, wRgb, whiteClip);
        }
        else
        {
            rgb = radRgb;
        }
    }
    float3 outWork = rgb;
#endif

    float hlRoll = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float shRoll = SanitizeFinite(cShadowRolloff, 0.0, 1.0);
    [branch]
    if (hlRoll > 0.0 || shRoll > 0.0)
    {
        float sigMax = sqrt(inMax);
#if SD_IS_HDR
        float wHl = 1.0 - hlRoll * smoothstep(0.60, 1.25, sigMax);
#else
        float wHl = 1.0 - hlRoll * smoothstep(0.50, 1.00, sigMax);
#endif
        float wSh = 1.0 - shRoll * (1.0 - smoothstep(0.05, 0.50, sigMax));
        outWork = lerp(workLin, outWork, wHl * wSh);
    }

    return float4(FromLinearWork(outWork), src.a);
}

technique SD_Neutralize <
    ui_label = "SD Neutralize";
    ui_tooltip = "Removes global color casts while keeping single-hue scenes and pure black intact.";
>
{
    pass Prepass64
    {
        VertexShader = VS_SD_Neutralize_Analysis;
        PixelShader = PS_SD_Neutralize_Prepass64;
        RenderTarget0 = SD_Neutralize_TexCell64;
        RenderTarget1 = SD_Neutralize_TexM64;
    }
    pass SeedDown8
    {
        VertexShader = VS_SD_Neutralize_Analysis;
        PixelShader = PS_SD_Neutralize_SeedDown8;
        RenderTarget = SD_Neutralize_TexM8;
    }
    pass ModeSeed
    {
        VertexShader = VS_SD_Neutralize_Analysis;
        PixelShader = PS_SD_Neutralize_ModeSeed;
        RenderTarget = SD_Neutralize_TexSeed1;
    }
    pass Refine64
    {
        VertexShader = VS_SD_Neutralize_Analysis;
        PixelShader = PS_SD_Neutralize_Refine64;
        RenderTarget0 = SD_Neutralize_TexRef64_0;
        RenderTarget1 = SD_Neutralize_TexRef64_1;
        RenderTarget2 = SD_Neutralize_TexRef64_2;
    }
    pass RefDown8
    {
        VertexShader = VS_SD_Neutralize_Analysis;
        PixelShader = PS_SD_Neutralize_RefDown8;
        RenderTarget0 = SD_Neutralize_TexRef8_0;
        RenderTarget1 = SD_Neutralize_TexRef8_1;
        RenderTarget2 = SD_Neutralize_TexRef8_2;
    }
    pass RefDown1
    {
        VertexShader = VS_SD_Neutralize_Analysis;
        PixelShader = PS_SD_Neutralize_RefDown1;
        RenderTarget0 = SD_Neutralize_TexRef1_0;
        RenderTarget1 = SD_Neutralize_TexRef1_1;
        RenderTarget2 = SD_Neutralize_TexRef1_2;
    }
    pass TemporalUpdate
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Neutralize_TemporalUpdate;
        RenderTarget = SD_Neutralize_TexStateA;
        ClearRenderTargets = false;
    }
    pass TemporalCopy
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Neutralize_TemporalCopy;
        RenderTarget = SD_Neutralize_TexStateB;
        ClearRenderTargets = false;
    }
    pass Apply
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Neutralize;
    }
}
