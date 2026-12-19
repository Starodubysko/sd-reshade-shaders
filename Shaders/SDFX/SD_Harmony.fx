// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform int cTechnique <
    ui_type = "combo";
    ui_items = "Natural\0Stylized\0";
    ui_label = "Technique";
    ui_tooltip = "Natural aligns existing colors without boosting saturation.\nStylized pulls harder, slightly darkens clashing hues and boosts faint palette colors.";
> = 0;

uniform int cHarmony <
    ui_type = "combo";
    ui_items = "Complementary\0Analogous\0Split-Complementary\0Triadic\0";
    ui_label = "Harmony";
    ui_tooltip = "Complementary balances two opposite hue families.\nAnalogous gathers colors into one hue family.\nSplit-Complementary pairs a main hue with two accents near its opposite.\nTriadic balances three evenly spaced hue families.";
> = 0;

uniform float cAmount <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Sets harmony strength.\nCtrl+Click to enter values greater than 1.";
> = 0.50;

uniform float3 cKeyColor <
    ui_type = "color";
    ui_label = "Key Color";
    ui_tooltip = "Follows the scene automatically when set to any gray.\nPick a color to lock the palette to its hue.";
> = float3(0.50, 0.50, 0.50);

uniform float cHighlightRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Highlight Rolloff";
    ui_tooltip = "Reduces palette pull on bright peaks and HDR highlights.";
> = 0.00;

uniform float cSkinProtect <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Skin Protect";
    ui_tooltip = "Reduces palette pull on skin tones.";
> = 0.00;

uniform bool cFreezePalette <
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Freeze Palette";
    ui_tooltip = "Holds the current automatic palette across camera moves.";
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

// 16 hue bins packed across four RGBA16F targets per mip level (4 bins per texture)
texture SD_Harmony_TexH64_0 < pooled = true; > { Width = 64; Height = 64; Format = RGBA16F; };
texture SD_Harmony_TexH64_1 < pooled = true; > { Width = 64; Height = 64; Format = RGBA16F; };
texture SD_Harmony_TexH64_2 < pooled = true; > { Width = 64; Height = 64; Format = RGBA16F; };
texture SD_Harmony_TexH64_3 < pooled = true; > { Width = 64; Height = 64; Format = RGBA16F; };

texture SD_Harmony_TexH8_0 < pooled = true; > { Width = 8; Height = 8; Format = RGBA16F; };
texture SD_Harmony_TexH8_1 < pooled = true; > { Width = 8; Height = 8; Format = RGBA16F; };
texture SD_Harmony_TexH8_2 < pooled = true; > { Width = 8; Height = 8; Format = RGBA16F; };
texture SD_Harmony_TexH8_3 < pooled = true; > { Width = 8; Height = 8; Format = RGBA16F; };

texture SD_Harmony_TexH1_0 < pooled = true; > { Width = 1; Height = 1; Format = RGBA16F; };
texture SD_Harmony_TexH1_1 < pooled = true; > { Width = 1; Height = 1; Format = RGBA16F; };
texture SD_Harmony_TexH1_2 < pooled = true; > { Width = 1; Height = 1; Format = RGBA16F; };
texture SD_Harmony_TexH1_3 < pooled = true; > { Width = 1; Height = 1; Format = RGBA16F; };

texture SD_Harmony_TexS64 < pooled = true; > { Width = 64; Height = 64; Format = R16F; };
texture SD_Harmony_TexS8 < pooled = true; > { Width = 8; Height = 8; Format = R16F; };
texture SD_Harmony_TexS1 < pooled = true; > { Width = 1; Height = 1; Format = R16F; };

texture SD_Harmony_TexStateA { Width = 10; Height = 1; Format = RGBA32F; };
texture SD_Harmony_TexStateB { Width = 10; Height = 1; Format = RGBA32F; };

sampler sSD_Harmony_H64_0 { Texture = SD_Harmony_TexH64_0; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Harmony_H64_1 { Texture = SD_Harmony_TexH64_1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Harmony_H64_2 { Texture = SD_Harmony_TexH64_2; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Harmony_H64_3 { Texture = SD_Harmony_TexH64_3; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };

sampler sSD_Harmony_H8_0 { Texture = SD_Harmony_TexH8_0; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Harmony_H8_1 { Texture = SD_Harmony_TexH8_1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Harmony_H8_2 { Texture = SD_Harmony_TexH8_2; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Harmony_H8_3 { Texture = SD_Harmony_TexH8_3; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };

sampler sSD_Harmony_H1_0 { Texture = SD_Harmony_TexH1_0; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Harmony_H1_1 { Texture = SD_Harmony_TexH1_1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Harmony_H1_2 { Texture = SD_Harmony_TexH1_2; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Harmony_H1_3 { Texture = SD_Harmony_TexH1_3; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

sampler sSD_Harmony_S64 { Texture = SD_Harmony_TexS64; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Harmony_S8 { Texture = SD_Harmony_TexS8; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Harmony_S1 { Texture = SD_Harmony_TexS1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

sampler sSD_Harmony_StateA { Texture = SD_Harmony_TexStateA; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Harmony_StateB { Texture = SD_Harmony_TexStateB; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }
float Min3(float3 c) { return min(c.r, min(c.g, c.b)); }

// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float3 SafePow(float3 x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : float3(0.0, 0.0, 0.0); }

#if SD_IS_HDR
// ITU-R BT.709 and BT.2020 matrices (D65 white point)
float3 Bt709ToBt2020(float3 c)
{
    return float3(dot(c, float3(0.6274039, 0.3292830, 0.0433131)),
                  dot(c, float3(0.0690973, 0.9195404, 0.0113623)),
                  dot(c, float3(0.0163914, 0.0880133, 0.8955953)));
}
#endif

#if BUFFER_COLOR_SPACE == 2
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

float WorkLuma(float3 c)
{
#if SD_IS_HDR
    return dot(c, float3(0.2627, 0.6780, 0.0593));
#else
    return dot(c, float3(0.2126, 0.7152, 0.0722));
#endif
}

// Non-negative working RGB maps to Oklab with exact unit row sums on M1 so neutrals keep zero chroma
float3 LinearToOklab(float3 pos)
{
#if SD_IS_HDR
    float3 lms = float3(
        dot(pos, float3(0.6167557708, 0.3601984168, 0.0230458124)),
        dot(pos, float3(0.2651330423, 0.6358393741, 0.0990275836)),
        dot(pos, float3(0.1001026038, 0.2039065224, 0.6959908738)));
#else
    float3 lms = float3(
        dot(pos, float3(0.4122214708, 0.5363325363, 0.0514459929)),
        dot(pos, float3(0.2119034982, 0.6806995452, 0.1073969566)),
        dot(pos, float3(0.0883024619, 0.2817188376, 0.6299787005)));
#endif
    float3 c = SafePow(lms, 1.0 / 3.0);
    return float3(
        dot(c, float3(0.2104542553,  0.7936177850, -0.0040720403)),
        dot(c, float3(1.9779984951, -2.4285922050,  0.4505937099)),
        dot(c, float3(0.0259040371,  0.7827717662, -0.8086758033)));
}

float3 LmsCbrtToLinear(float3 lmsC)
{
    float3 lms = lmsC * lmsC * lmsC;
#if SD_IS_HDR
    return float3(
        dot(lms, float3( 2.1399067815, -1.2463895836,  0.1064828021)),
        dot(lms, float3(-0.8847358055,  2.1632309490, -0.2784951435)),
        dot(lms, float3(-0.0485736820, -0.4545031683,  1.5030768503)));
#else
    return float3(
        dot(lms, float3( 4.0767416613, -3.3077115901,  0.2309699287)),
        dot(lms, float3(-1.2684380041,  2.6097574004, -0.3413193963)),
        dot(lms, float3(-0.0041960865, -0.7034186144,  1.7076147009)));
#endif
}

float KeyColorSat(float3 keyRgb)
{
    float3 k = SanitizeFinite(keyRgb, 0.0, 1.0);
    float mx = Max3(k);
    return (mx > 1e-6) ? ((mx - Min3(k)) / max(mx, 1e-6)) : 0.0;
}

float WrapAngle(float a)
{
    const float TWO_PI = 6.2831853072;
    return frac(a * (1.0 / TWO_PI) + 1.0) * TWO_PI;
}

float KeyColorHue(float3 keyRgb)
{
    float3 lin = SrgbToLinear(SanitizeFinite(keyRgb, 0.0, 1.0));
#if SD_IS_HDR
    lin = Bt709ToBt2020(lin);
#endif
    float3 lab = LinearToOklab(max(lin, 0.0));
    float len2 = lab.y * lab.y + lab.z * lab.z;
    return (len2 > 1e-20) ? WrapAngle(atan2(lab.z, (len2 > 1e-20) ? lab.y : 1.0)) : 0.0;
}

// Template rotational symmetry order wraps temporal deltas along the shortest equivalent palette path
float HarmonySymmetry(int harmony)
{
    return (harmony == 0) ? 2.0 : ((harmony == 3) ? 3.0 : 1.0);
}

float ModularAngleDiff(float target, float current, float sym)
{
    float d = sym * (target - current);
    return atan2(sin(d), cos(d)) / sym;
}

// Smooth C2 algebraic knee bounded strictly below knee plus span
float C2Knee(float x, float knee, float span)
{
    float over = max(x - knee, 0.0);
    float t = min(over * rcp(max(span, 1e-30)), 1e8);
    return (over > 0.0) ? (knee + span * (t * rsqrt(1.0 + t * t))) : x;
}

float4 SanitizeBin4(float4 v)
{
    return (v >= 0.0) ? min(v, 65504.0) : float4(0.0, 0.0, 0.0, 0.0);
}

// Exact first and second angular derivatives of the log-sum-exp Von Mises potential (u2 is at least -1)
void EvalVonMises(float h, float phi, int harmony, out float u1, out float u2)
{
    float d = h - phi;
    float s0, c0;
    sincos(d, s0, c0);

    [branch]
    if (harmony == 0) // Complementary (0 and 180 deg, kappa 1.8 keeps repulsor slopes smooth on compressed gradients)
    {
        float kc = 1.8 * c0;
        float e2 = exp(-2.0 * abs(kc));
        float th = ((kc >= 0.0) ? 1.0 : -1.0) * ((1.0 - e2) / (1.0 + e2));
        u1 = -th * s0;
        u2 = -th * c0 + 1.8 * (1.0 - th * th) * s0 * s0;
    }
    else [branch] if (harmony == 1) // Analogous (0 deg)
    {
        u1 = -s0;
        u2 = -c0;
    }
    else // Split-Complementary (0 and plus/minus 142 deg nominal, attractors at 0 and plus/minus 152.6 deg) or Triadic (0 and plus/minus 120 deg)
    {
        bool isSplit = (harmony == 2);
        float csK = isSplit ? -0.7880107536 : -0.5;
        float snK = isSplit ?  0.6156614753 :  0.8660254038;
        float kap = isSplit ?  2.8          :  2.7;

        float3 cv = float3(c0, c0 * csK + s0 * snK, c0 * csK - s0 * snK);
        float3 sv = float3(s0, s0 * csK - c0 * snK, s0 * csK + c0 * snK);

        float3 z = kap * cv;
        float3 e = exp(z - Max3(z));
        float3 p = e * rcp(e.x + e.y + e.z);

        u1 = -dot(p, sv);
        u2 = -dot(p, cv) + kap * max(dot(p, sv * sv) - u1 * u1, 0.0);
    }
}

float4 HarmonyKernel4(float4 c0, float4 s0, float csK, float snK, float w1, float w2)
{
    float4 c1 = c0 * csK + s0 * snK;
    float4 c2 = c0 * csK - s0 * snK;
    return exp(5.0 * (c0 - 1.0)) + w1 * exp(5.0 * (c1 - 1.0)) + w2 * exp(5.0 * (c2 - 1.0));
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

// Push triangle off-screen in NDC when inactive or locked to a chromatic Key Color
void VS_SD_Harmony_Analysis(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    bool active = (cAmount > 0.0) && (KeyColorSat(cKeyColor) < 0.04);
    position = active ? position : float4(2.0, 2.0, 0.0, 1.0);
}

// 64x64 stratified 4x4 grid accumulating SDR/HDR-matched hue weights and skin-plausible share
void PS_SD_Harmony_Prepass64(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 rt0 : SV_Target0, out float4 rt1 : SV_Target1,
    out float4 rt2 : SV_Target2, out float4 rt3 : SV_Target3,
    out float rt4 : SV_Target4)
{
    const float PI = 3.1415926536;
    const float INV_TWO_PI = 0.1591549431;

    float4 b03 = 0.0;
    float4 b47 = 0.0;
    float4 b811 = 0.0;
    float4 b1215 = 0.0;
    float sAcc = 0.0;

    [loop]
    for (int t = 0; t < 16; ++t)
    {
        float sy = floor((float)t * 0.25);
        float sx = (float)t - sy * 4.0;
        float2 uv = texcoord + (float2(sx, sy) - 1.5) * (1.0 / 256.0);
        float3 srcRgb = SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(uv, 0.0, 0.0)).rgb, -65504.0, 65504.0);
        float3 pos = max(ToLinearWork(srcRgb), 0.0);
        float3 lab = LinearToOklab(pos);
        float L = lab.x;
        float C = sqrt(lab.y * lab.y + lab.z * lab.z);

        // Smooth border taper suppresses screen-border overlays while keeping wide frame coverage stable under camera orbits
        float2 edge = smoothstep(0.0, 0.12, min(uv, 1.0 - uv));
        float2 sw = sin(PI * uv);
        float wSpatial = edge.x * edge.y * (0.55 + 0.45 * sw.x * sw.y);
        float wLo = smoothstep(0.08, 0.22, L);
        // Diffuse tones up to 0.95 stay identical across SDR and HDR while extreme emissives roll off
        float wHi = 1.0 - 0.70 * smoothstep(0.95, 1.80, L);
        float cCap = min(C, 0.35);
        float c2 = cCap * cCap;
        float wChroma = (c2 / (c2 + 0.0016)) * (cCap / (cCap + 0.35));
        float w = wSpatial * wLo * wHi * wChroma;

        // Guard atan2(0, 0) which is undefined and can emit NaN on OpenGL and Vulkan drivers
        if (C > 1e-7 && w > 0.0)
        {
            float h = atan2(lab.z, lab.y);
            float fBin = frac(h * INV_TWO_PI + 1.0) * 16.0;
            float fIdx = floor(fBin);
            int i0 = (int)fIdx;
            if (i0 >= 16)
                i0 -= 16;
            int i1 = (i0 == 15) ? 0 : (i0 + 1);
            float f1 = fBin - fIdx;
            float w0 = w * (1.0 - f1);
            float w1 = w * f1;

            b03   += float4(i0 == 0,  i0 == 1,  i0 == 2,  i0 == 3)  * w0 + float4(i1 == 0,  i1 == 1,  i1 == 2,  i1 == 3)  * w1;
            b47   += float4(i0 == 4,  i0 == 5,  i0 == 6,  i0 == 7)  * w0 + float4(i1 == 4,  i1 == 5,  i1 == 6,  i1 == 7)  * w1;
            b811  += float4(i0 == 8,  i0 == 9,  i0 == 10, i0 == 11) * w0 + float4(i1 == 8,  i1 == 9,  i1 == 10, i1 == 11) * w1;
            b1215 += float4(i0 == 12, i0 == 13, i0 == 14, i0 == 15) * w0 + float4(i1 == 12, i1 == 13, i1 == 14, i1 == 15) * w1;

            float skGate = smoothstep(0.20, 0.28, L) * (1.0 - smoothstep(0.86, 0.94, L))
                         * smoothstep(0.02, 0.04, C) * (1.0 - smoothstep(0.14, 0.19, C));
            float skC = max(cos(h - 0.9250245036), 0.0);
            float sk2 = skC * skC;
            float sk4 = sk2 * sk2;
            sAcc += w * skGate * (sk4 * sk4 * sk2);
        }
    }

    // 16x factor (256 / 16 taps) lifts low-chroma scenes well above FP16 subnormals while peaking at 128
    rt0 = b03 * 16.0;
    rt1 = b47 * 16.0;
    rt2 = b811 * 16.0;
    rt3 = b1215 * 16.0;
    rt4 = sAcc * 16.0;
}

void PS_SD_Harmony_Down8(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 rt0 : SV_Target0, out float4 rt1 : SV_Target1,
    out float4 rt2 : SV_Target2, out float4 rt3 : SV_Target3,
    out float rt4 : SV_Target4)
{
    rt0 = Downsample8x8(sSD_Harmony_H64_0, texcoord, 1.0 / 64.0);
    rt1 = Downsample8x8(sSD_Harmony_H64_1, texcoord, 1.0 / 64.0);
    rt2 = Downsample8x8(sSD_Harmony_H64_2, texcoord, 1.0 / 64.0);
    rt3 = Downsample8x8(sSD_Harmony_H64_3, texcoord, 1.0 / 64.0);
    rt4 = Downsample8x8(sSD_Harmony_S64,   texcoord, 1.0 / 64.0).x;
}

void PS_SD_Harmony_Down1(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 rt0 : SV_Target0, out float4 rt1 : SV_Target1,
    out float4 rt2 : SV_Target2, out float4 rt3 : SV_Target3,
    out float rt4 : SV_Target4)
{
    rt0 = Downsample8x8(sSD_Harmony_H8_0, texcoord, 1.0 / 8.0);
    rt1 = Downsample8x8(sSD_Harmony_H8_1, texcoord, 1.0 / 8.0);
    rt2 = Downsample8x8(sSD_Harmony_H8_2, texcoord, 1.0 / 8.0);
    rt3 = Downsample8x8(sSD_Harmony_H8_3, texcoord, 1.0 / 8.0);
    rt4 = Downsample8x8(sSD_Harmony_S8,   texcoord, 1.0 / 8.0).x;
}

// 10x1 RGBA32F temporal state machine:
//   texel 0: (phi, valid, harmony, cutPending)
//   texel 1: (frameMod, 0, finalPhi in StateB, 0)
//   texels 2..5: EMA-smoothed normalized 16-bin histogram (suppresses transient occlusions and orbit jitter)
//   texels 6..9: pre-cut raw normalized 16-bin histogram (drives exact L1 total-variation hard-cut detection)
float4 PS_SD_Harmony_TemporalUpdate(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    // Clear valid flag while inactive or manually locked so resuming Auto always snaps cleanly
    [branch]
    if (SanitizeFinite(cAmount, 0.0, 65504.0) <= 0.0 || KeyColorSat(cKeyColor) >= 0.04)
        return float4(0.0, 0.0, 0.0, 0.0);

    const float TWO_PI = 6.2831853072;
    const float SKIN_CENTER = 0.9250245036;
    const float FRAME_MOD = 65536.0;

    float4 prev0   = tex2Dlod(sSD_Harmony_StateB, float4(0.05, 0.5, 0.0, 0.0));
    float4 prev1   = tex2Dlod(sSD_Harmony_StateB, float4(0.15, 0.5, 0.0, 0.0));
    float4 ema03   = tex2Dlod(sSD_Harmony_StateB, float4(0.25, 0.5, 0.0, 0.0));
    float4 ema47   = tex2Dlod(sSD_Harmony_StateB, float4(0.35, 0.5, 0.0, 0.0));
    float4 ema811  = tex2Dlod(sSD_Harmony_StateB, float4(0.45, 0.5, 0.0, 0.0));
    float4 ema1215 = tex2Dlod(sSD_Harmony_StateB, float4(0.55, 0.5, 0.0, 0.0));
    float4 pr03    = tex2Dlod(sSD_Harmony_StateB, float4(0.65, 0.5, 0.0, 0.0));
    float4 pr47    = tex2Dlod(sSD_Harmony_StateB, float4(0.75, 0.5, 0.0, 0.0));
    float4 pr811   = tex2Dlod(sSD_Harmony_StateB, float4(0.85, 0.5, 0.0, 0.0));
    float4 pr1215  = tex2Dlod(sSD_Harmony_StateB, float4(0.95, 0.5, 0.0, 0.0));

    bool phiValid = (prev0.x >= 0.0 && prev0.x <= TWO_PI);
    float prevPhi = phiValid ? prev0.x : 0.0;
    float prevValid = (phiValid && prev0.y >= 0.5 && prev0.y <= 1.5) ? 1.0 : 0.0;
    float prevHarmony = (prev0.z >= -0.5 && prev0.z <= 4.5) ? prev0.z : -1.0;
    float prevCutPending = (prev0.w >= 0.5 && prev0.w <= 1.5) ? 1.0 : 0.0;
    float prevFrameMod = (prev1.x >= 0.0 && prev1.x <= FRAME_MOD) ? prev1.x : 0.0;

    int harmony = clamp(cHarmony, 0, 3);
    float sym = HarmonySymmetry(harmony);
    float curFrameMod = (float)(max(uFramecount, 0) & 65535);

    float4 out0 = float4(prevPhi, prevValid, prevHarmony, prevCutPending);
    float4 out1 = float4(curFrameMod, 0.0, 0.0, 0.0);
    float4 outE03 = ema03;
    float4 outE47 = ema47;
    float4 outE811 = ema811;
    float4 outE1215 = ema1215;
    float4 outP03 = pr03;
    float4 outP47 = pr47;
    float4 outP811 = pr811;
    float4 outP1215 = pr1215;

    // Freeze valid state during screenshot capture or when Freeze Palette is enabled
    [branch]
    if (!((uScreenshot || cFreezePalette) && prevValid >= 0.5))
    {
        float4 h03   = SanitizeBin4(tex2Dlod(sSD_Harmony_H1_0, float4(0.5, 0.5, 0.0, 0.0)));
        float4 h47   = SanitizeBin4(tex2Dlod(sSD_Harmony_H1_1, float4(0.5, 0.5, 0.0, 0.0)));
        float4 h811  = SanitizeBin4(tex2Dlod(sSD_Harmony_H1_2, float4(0.5, 0.5, 0.0, 0.0)));
        float4 h1215 = SanitizeBin4(tex2Dlod(sSD_Harmony_H1_3, float4(0.5, 0.5, 0.0, 0.0)));

        float totalWScaled = dot(h03 + h47 + h811 + h1215, float4(1.0, 1.0, 1.0, 1.0));
        float totalW = totalWScaled * (1.0 / 256.0);

        // Monochrome or pure black frames hold existing valid state (preserving prevHarmony so switches still snap later)
        [branch]
        if (totalW <= 1e-6)
        {
            float holdPhi = (prevValid >= 0.5) ? prevPhi : SKIN_CENTER;
            float holdHarm = (prevValid >= 0.5) ? prevHarmony : (float)harmony;
            out0 = float4(holdPhi, prevValid, holdHarm, 0.0);
        }
        else
        {
            float invWScaled = rcp(totalWScaled);
            float4 p03   = h03 * invWScaled;
            float4 p47   = h47 * invWScaled;
            float4 p811  = h811 * invWScaled;
            float4 p1215 = h1215 * invWScaled;

            float dtMs = (uFrametime >= 0.0 && uFrametime <= 10000.0) ? uFrametime : -1.0;
            float frameGap = curFrameMod - prevFrameMod;
            if (frameGap < 0.0)
                frameGap += FRAME_MOD;

            // IEEE-safe range check catches NaN, Inf, negative lanes and uninitialized zero history in one pass
            float4 eMin4 = min(min(ema03, ema47), min(ema811, ema1215));
            float4 pMin4 = min(min(pr03, pr47), min(pr811, pr1215));
            float eSum = dot(ema03 + ema47 + ema811 + ema1215, float4(1.0, 1.0, 1.0, 1.0));
            float pSum = dot(pr03 + pr47 + pr811 + pr1215, float4(1.0, 1.0, 1.0, 1.0));
            bool histValid = (min(min(eMin4.x, eMin4.y), min(eMin4.z, eMin4.w)) >= 0.0)
                && (min(min(pMin4.x, pMin4.y), min(pMin4.z, pMin4.w)) >= 0.0)
                && (eSum >= 0.5 && eSum <= 2.0)
                && (pSum >= 0.5 && pSum <= 2.0);

            bool isReset = (prevValid < 0.5)
                || !histValid
                || (uFramecount <= 1)
                || (abs(prevHarmony - (float)harmony) > 0.5)
                || (dtMs > 500.0)
                || (dtMs < 0.0)
                || (frameGap > 2.5);

            // Exact 16-bin L1 total variation against pre-cut baseline catches hard scene cuts while ignoring smooth orbits
            float tvJump = dot(abs(p03 - pr03) + abs(p47 - pr47) + abs(p811 - pr811) + abs(p1215 - pr1215), float4(1.0, 1.0, 1.0, 1.0));
            bool bigChange = !isReset && (tvJump > 0.85);
            bool doSnap = isReset || (bigChange && prevCutPending >= 0.5);

            // Hold pre-cut baseline for one frame to reject single-frame flashes before snapping
            [branch]
            if (bigChange && !doSnap)
            {
                out0 = float4(prevPhi, 1.0, (float)harmony, 1.0);
            }
            else
            {
                float dtSec = clamp(dtMs * 0.001, 0.0005, 0.5);
                outE03   = p03;
                outE47   = p47;
                outE811  = p811;
                outE1215 = p1215;

                if (!doSnap)
                {
                    float alphaH = 1.0 - exp(-dtSec * (1.0 / 2.0));
                    outE03   = ema03   + alphaH * (p03   - ema03);
                    outE47   = ema47   + alphaH * (p47   - ema47);
                    outE811  = ema811  + alphaH * (p811  - ema811);
                    outE1215 = ema1215 + alphaH * (p1215 - ema1215);
                    float invEma = rcp(max(dot(outE03 + outE47 + outE811 + outE1215, float4(1.0, 1.0, 1.0, 1.0)), 1e-12));
                    outE03   *= invEma;
                    outE47   *= invEma;
                    outE811  *= invEma;
                    outE1215 *= invEma;
                }

                // Exact max(cos(ang - 53 deg), 0)^10 skin anchor weights at bins 0..7 (bins 8..15 are below 1e-6)
                const float4 SK03 = float4(0.0062335443, 0.2256171722, 0.9067725008, 0.7235572348);
                const float4 SK47 = float4(0.1055709878, 0.0011292241, 0.0, 0.0);
                float skinPlausible = SanitizeFinite(tex2Dlod(sSD_Harmony_S1, float4(0.5, 0.5, 0.0, 0.0)).x, 0.0, 65504.0);
                float skinPlausibleShare = skinPlausible * invWScaled;
                // Apply skin prior to unsmoothed bins before 3-tap smoothing so adjacent hues cannot leak into the 45 deg bin
                float skinBoost = 5.50 * smoothstep(0.02, 0.04, skinPlausibleShare);
                float4 b03 = outE03 * (1.0 + skinBoost * SK03);
                float4 b47 = outE47 * (1.0 + skinBoost * SK47);

                // Cyclic 3-tap pre-smoothing removes the 16-bin mid-bin sqrt ripple before sublinear taming
                float4 s03   = 0.50 * b03      + 0.25 * float4(outE1215.w, b03.xyz)      + 0.25 * float4(b03.yzw,      b47.x);
                float4 s47   = 0.50 * b47      + 0.25 * float4(b03.w,      b47.xyz)      + 0.25 * float4(b47.yzw,      outE811.x);
                float4 s811  = 0.50 * outE811  + 0.25 * float4(b47.w,      outE811.xyz)  + 0.25 * float4(outE811.yzw,  outE1215.x);
                float4 s1215 = 0.50 * outE1215 + 0.25 * float4(outE811.w,  outE1215.xyz) + 0.25 * float4(outE1215.yzw, b03.x);

                float4 q03   = sqrt(s03);
                float4 q47   = sqrt(s47);
                float4 q811  = sqrt(s811);
                float4 q1215 = sqrt(s1215);

                // Bin cosines and sines for 0, 22.5, 45, 67.5 deg (remaining quadrants follow by 90 deg quarter-turns)
                const float4 C1_03 = float4(1.0, 0.9238795325, 0.7071067812, 0.3826834324);
                const float4 S1_03 = float4(0.0, 0.3826834324, 0.7071067812, 0.9238795325);

                float csK = -1.0;
                float snK = 0.0;
                float w1 = 1.0;
                float w2 = 0.0;
                if (harmony == 1)
                {
                    csK = 1.0;
                    w1 = 0.0;
                }
                else if (harmony == 2)
                {
                    csK = -0.8660254038;
                    snK = 0.5;
                    w1 = 0.60;
                    w2 = 0.60;
                }
                else if (harmony == 3)
                {
                    csK = -0.5;
                    snK = 0.8660254038;
                    w1 = 1.0;
                    w2 = 1.0;
                }

                // Incumbent peak hysteresis suppresses mode hopping on multimodal scenes without biasing cold starts or hard cuts
                float stickyW = doSnap ? 0.0 : 0.35;
                float symPrev = sym * prevPhi;

                // Track neighbor scores in scalars instead of an array for 3-point parabolic refinement
                float dPhiStep = (TWO_PI / sym) * (1.0 / 32.0);
                int bestIdx = 0;
                float bestScore = -1.0;
                float score0 = 0.0;
                float score31 = 0.0;
                float prevScore = 0.0;
                float bestPrev = 0.0;
                float bestNext = 0.0;

                [loop]
                for (int m = 0; m < 32; ++m)
                {
                    float phiM = (float)m * dPhiStep;
                    float sinPhi, cosPhi;
                    sincos(phiM, sinPhi, cosPhi);
                    float4 cQ = C1_03 * cosPhi + S1_03 * sinPhi;
                    float4 sQ = S1_03 * cosPhi - C1_03 * sinPhi;
                    float sc = 0.0;
                    [loop]
                    for (int qi = 0; qi < 4; ++qi)
                    {
                        float4 qVec = (qi < 2) ? ((qi == 0) ? q03 : q47) : ((qi == 2) ? q811 : q1215);
                        sc += dot(qVec, HarmonyKernel4(cQ, sQ, csK, snK, w1, w2));
                        float4 nextC = -sQ;
                        sQ = cQ;
                        cQ = nextC;
                    }

                    sc *= 1.0 + stickyW * exp(2.5 * (cos((float)m * (TWO_PI / 32.0) - symPrev) - 1.0));

                    if (m == 0)
                        score0 = sc;
                    if (m == 31)
                        score31 = sc;
                    if (m == bestIdx + 1)
                        bestNext = sc;
                    if (sc > bestScore)
                    {
                        bestScore = sc;
                        bestIdx = m;
                        bestPrev = prevScore;
                    }
                    prevScore = sc;
                }

                float jPrev = (bestIdx == 0) ? score31 : bestPrev;
                float jCurr = bestScore;
                float jNext = (bestIdx == 31) ? score0 : bestNext;
                float denom = min(jPrev - 2.0 * jCurr + jNext, -1e-6);
                float subOff = clamp(0.5 * (jPrev - jNext) / denom, -0.5, 0.5);
                float solvedPhi = WrapAngle(((float)bestIdx + subOff) * dPhiStep);

                float newPhi = solvedPhi;
                if (!doSnap)
                {
                    // 12 deg dead-zone hysteresis prevents palette drift under small camera or DoF jitter
                    const float DEAD_ZONE = 0.2094395102;
                    float dPhi = ModularAngleDiff(solvedPhi, prevPhi, sym);
                    float absDiff = abs(dPhi);
                    if (absDiff > DEAD_ZONE)
                    {
                        float excess = ((dPhi >= 0.0) ? 1.0 : -1.0) * (absDiff - DEAD_ZONE);
                        float alpha = 1.0 - exp(-dtSec * (1.0 / 2.2));
                        // 18 deg/s slew cap guarantees smooth transitions instead of sudden palette pops
                        float maxStep = 0.3141592654 * dtSec;
                        float step = clamp(alpha * excess, -maxStep, maxStep);
                        newPhi = WrapAngle(prevPhi + step);
                    }
                    else
                    {
                        newPhi = prevPhi;
                    }
                }

                out0 = float4(newPhi, 1.0, (float)harmony, 0.0);
                out1 = float4(curFrameMod, 0.0, 0.0, 0.0);
                outP03 = p03;
                outP47 = p47;
                outP811 = p811;
                outP1215 = p1215;
            }
        }
    }

    if (texcoord.x < 0.5)
    {
        if (texcoord.x < 0.2) return (texcoord.x < 0.1) ? out0 : out1;
        if (texcoord.x < 0.3) return outE03;
        return (texcoord.x < 0.4) ? outE47 : outE811;
    }
    if (texcoord.x < 0.7) return (texcoord.x < 0.6) ? outE1215 : outP03;
    if (texcoord.x < 0.8) return outP47;
    return (texcoord.x < 0.9) ? outP811 : outP1215;
}

float4 PS_SD_Harmony_TemporalCopy(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 st = tex2Dlod(sSD_Harmony_StateA, float4(texcoord, 0.0, 0.0));

    // Resolve Key Color once per frame into StateB texel 1.z so full-res Apply skips Oklab hue conversion
    [branch]
    if (texcoord.x >= 0.1 && texcoord.x < 0.2 && cAmount > 0.0)
    {
        float keySat = KeyColorSat(cKeyColor);
        float manualMix = smoothstep(0.0, 0.04, keySat);
        float phi = SanitizeFinite(tex2Dlod(sSD_Harmony_StateA, float4(0.05, 0.5, 0.0, 0.0)).x, 0.0, 6.2831853072);

        [branch]
        if (manualMix > 0.0)
        {
            float keyPhi = KeyColorHue(cKeyColor);
            phi = (manualMix < 1.0)
                ? WrapAngle(phi + manualMix * ModularAngleDiff(keyPhi, phi, HarmonySymmetry(clamp(cHarmony, 0, 3))))
                : WrapAngle(keyPhi);
        }
        st.z = phi;
    }

    return st;
}

float4 PS_SD_Harmony(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float rawAmt = SanitizeFinite(cAmount, 0.0, 65504.0);

    [branch]
    if (rawAmt <= 0.0)
        return src;

    float3 safeSrc = SanitizeFinite(src.rgb, -65504.0, 65504.0);
    float3 workLin = ToLinearWork(safeSrc);
    float3 pos = max(workLin, 0.0);
    float3 neg = workLin - pos;

    float inMax = Max3(pos);
    float inMin = Min3(pos);

    // Bypass Oklab on neutrals where atan2 hue is ill-conditioned and matrix round-trips drift
    [branch]
    if (inMax - inMin <= max(1e-7, 1e-5 * inMax))
        return float4(safeSrc, src.a);

    // Smooth L8 peak norm protects bright peaks and HDR emissives without channel-crossing kinks
    float hlRoll = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float hlKeep = 1.0;
    [branch]
    if (hlRoll > 0.0)
    {
        float3 uP = pos * rcp(max(inMax, 1e-30));
        float3 uP2 = uP * uP;
        float3 uP4 = uP2 * uP2;
        float peakP = sqrt(inMax * sqrt(sqrt(sqrt(dot(uP4, uP4)))));
#if SD_IS_HDR
        hlKeep = 1.0 - hlRoll * smoothstep(0.55, 1.50, peakP);
#else
        hlKeep = 1.0 - hlRoll * smoothstep(0.55, 1.00, peakP);
#endif
        [branch]
        if (hlKeep <= 0.0)
            return float4(safeSrc, src.a);
    }

    int tech = clamp(cTechnique, 0, 1);
    int harmony = clamp(cHarmony, 0, 3);
    float phi = SanitizeFinite(tex2Dlod(sSD_Harmony_StateB, float4(0.15, 0.5, 0.0, 0.0)).z, 0.0, 6.2831853072);

    float3 lab = LinearToOklab(pos);
    float L = lab.x;
    float C = sqrt(lab.y * lab.y + lab.z * lab.z);

    [branch]
    if (L <= 1e-7 || C <= 1e-7)
        return float4(safeSrc, src.a);

    float h = atan2(lab.z, lab.y);
    float u1, u2;
    EvalVonMises(h, phi, harmony, u1, u2);

    // Asymptotic strength bounds lambda at or below 0.85 so dh'/dh stays at least 0.15 even under overdrive
    float effScale = (tech == 0) ? (rawAmt / (rawAmt + 0.45)) : (rawAmt / (rawAmt + 0.35));
    float lambdaEff = ((tech == 0) ? 0.75 : 0.85) * effScale;

    float skinProt = SanitizeFinite(cSkinProtect, 0.0, 1.0);
    float effKeep = hlKeep;
    [branch]
    if (skinProt > 0.0)
    {
        float4 skS = saturate(float4(L, L, C, C) * float4(1.0 / 0.07, -1.0 / 0.08, 1.0 / 0.02, -1.0 / 0.04)
                            + float4(-0.25 / 0.07, 0.88 / 0.08, -0.02 / 0.02, 0.18 / 0.04));
        skS = skS * skS * (3.0 - 2.0 * skS);
        float2 skP = skS.xy * skS.zw;
        float skC = max(dot(lab.yz, float2(0.6018150232, 0.7986355100)) * rcp(C), 0.0);
        float sk2 = skC * skC;
        float sk4 = sk2 * sk2;
        effKeep *= 1.0 - skinProt * (skP.x * skP.y) * (sk4 * sk4 * sk2);
    }
    lambdaEff *= effKeep;

    float dh = lambdaEff * u1;
    float hNew = h + dh;

    // Bounded rational ramp keeps on-axis colors at full chroma without steep banding cliffs on compressed bright gradients
    float u2Pos = max(u2, 0.0);
    float u2Sq = u2Pos * u2Pos;
    float spU2 = u2Sq / (u2Sq + 1.20);
    float gammaC = (tech == 0) ? 0.75 : 1.35;
    float kC = rcp(1.0 + gammaC * lambdaEff * spU2);

    float L1 = L;
    float C1 = C * kC;
    float resGain = 0.0;
    float S = C / max(L, 1e-6);

    [branch]
    if (tech == 1)
    {
        // Mild collinear density darkening on receding off-axis hues avoids chalky gray outliers
        float recede = 1.0 - kC;
        L1 = L * (1.0 - 0.14 * recede * (S / (S + 0.12)));

        // Axis-aligned micro-chroma resonance lifts faint ambient PBR tones while ignoring 8-bit noise and pure gray
        float aAlign = saturate(-u2);
        float align = aAlign * aAlign;
        float cSq = C * C;
        float resBand = (cSq / (cSq + 0.000036)) * exp(-(S * S) * (1.0 / 0.025));
        resGain = 0.55 * effScale * effKeep * align * resBand;
        C1 *= 1.0 + resGain;
    }

    float sinH, cosH;
    sincos(hNew, sinH, cosH);

    // Smooth LMS positivity-cone knee keeps cube-root LMS strictly positive before linear RGB inversion
    float3 kVec = float3(0.3963377922, -0.1055613423, -0.0894841821) * cosH
                + float3(0.2158037581, -0.0638541748, -1.2914855379) * sinH;
    // Max amplitudes of kVec.x (0.451) and kVec.y (0.123) stay below 2/3, so only -kVec.z can exceed the 2/3 cap
    float uKs = -kVec.z - (2.0 / 3.0);
    float sLmsMax = rcp((2.0 / 3.0) + 0.5 * (uKs + sqrt(uKs * uKs + 0.02)));
    float sTarget = C1 / max(L1, 1e-7);
    float sSafe = C2Knee(sTarget, 0.85 * sLmsMax, 0.145 * sLmsMax);
    float cSafe = L1 * sSafe;

    float3 lmsC = L1 + cSafe * kVec;
    float3 rgb = LmsCbrtToLinear(lmsC);

    // Smooth rotation and lift gate opens gamut knees for modified colors while leaving on-axis colors uncompressed
    float actSq = dh * dh + resGain * resGain;
    float rotAct = actSq / (actSq + 0.0064);

    // C2 linear-RGB positivity-cone compression avoids the Oklab blue-primary hook seam and keeps channels non-negative
    float yIn = WorkLuma(pos);
    float yOut = max(WorkLuma(rgb), L1 * L1 * L1 * 0.15);
    float rIn = (yIn > 1e-30) ? saturate(1.0 - inMin / max(yIn, 1e-30)) : 0.0;
    float rOut = max(1.0 - Min3(rgb) / max(yOut, 1e-30), 0.0);
    float rIn2 = rIn * rIn;
    float rIn3 = rIn2 * rIn;
    float rIn4 = rIn2 * rIn2;
    float rSpan = (1.0 - rIn) * (0.12 + 0.88 * rIn3) + 0.18 * rotAct * rIn4;
    float rKnee = 1.0 - rSpan;
    float rSafe = C2Knee(rOut, rKnee, rSpan);
    float posScale = (rOut > 1e-12) ? (rSafe / max(rOut, 1e-12)) : 1.0;
    rgb = max(yOut + (rgb - yOut) * posScale, 0.0);

    // Peak-channel radiance guard caps high-gain hue rotations smoothly and keeps SDR inside unit range
    float outMax = Max3(rgb);
#if SD_IS_HDR
    float peakKnee = inMax;
    float peakSpan = 0.25 * inMax;
#else
    float head;
    float squeeze;
    if (inMax < 1.0)
    {
        float u = max(1.0 - inMax, 0.0);
        float aHead = 0.25 * inMax;
        float bHead = (u * u) / (u + 0.15);
        float invSum = rcp(max(aHead + bHead, 1e-30));
        head = aHead * bHead * invSum;
        squeeze = aHead * invSum;
    }
    else
    {
        float v = max(inMax - 1.0, 0.0);
        float invDen = rcp(v + 0.25);
        float v2Den = (v * v) * invDen;
        head = 0.25 * v2Den;
        squeeze = saturate(1.0 - v2Den * rcp(max(inMax, 1e-30)));
    }
    // Gate SDR peak-knee drop by chromatic displacement S^2 * actSq so near-white highlights transition continuously into white
    float dispSq = (S * S) * actSq;
    float peakGate = dispSq / (dispSq + 0.0002);
    float kneeDrop = 0.15 * inMax * peakGate * (squeeze * squeeze);
    float peakKnee = inMax - kneeDrop;
    float peakSpan = head + kneeDrop;
#endif
    float tMax = C2Knee(outMax, peakKnee, peakSpan);
    float peakScale = (outMax > peakKnee) ? (tMax / max(outMax, 1e-30)) : 1.0;
    float3 outPos = rgb * peakScale;

    // Rescale negative out-of-gamut scRGB channels by positive energy ratio to prevent sharpening halo amplification
    float negScale = (outPos.r + outPos.g + outPos.b) * rcp(max(pos.r + pos.g + pos.b, 1e-30));
    return float4(FromLinearWork(outPos + neg * negScale), src.a);
}

technique SD_Harmony <
    ui_label = "SD Harmony";
    ui_tooltip = "Unifies scattered hues into a harmonic palette while keeping neutral tones unchanged.";
>
{
    pass Prepass64
    {
        VertexShader = VS_SD_Harmony_Analysis;
        PixelShader = PS_SD_Harmony_Prepass64;
        RenderTarget0 = SD_Harmony_TexH64_0;
        RenderTarget1 = SD_Harmony_TexH64_1;
        RenderTarget2 = SD_Harmony_TexH64_2;
        RenderTarget3 = SD_Harmony_TexH64_3;
        RenderTarget4 = SD_Harmony_TexS64;
    }
    pass Down8
    {
        VertexShader = VS_SD_Harmony_Analysis;
        PixelShader = PS_SD_Harmony_Down8;
        RenderTarget0 = SD_Harmony_TexH8_0;
        RenderTarget1 = SD_Harmony_TexH8_1;
        RenderTarget2 = SD_Harmony_TexH8_2;
        RenderTarget3 = SD_Harmony_TexH8_3;
        RenderTarget4 = SD_Harmony_TexS8;
    }
    pass Down1
    {
        VertexShader = VS_SD_Harmony_Analysis;
        PixelShader = PS_SD_Harmony_Down1;
        RenderTarget0 = SD_Harmony_TexH1_0;
        RenderTarget1 = SD_Harmony_TexH1_1;
        RenderTarget2 = SD_Harmony_TexH1_2;
        RenderTarget3 = SD_Harmony_TexH1_3;
        RenderTarget4 = SD_Harmony_TexS1;
    }
    pass TemporalUpdate
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Harmony_TemporalUpdate;
        RenderTarget = SD_Harmony_TexStateA;
        ClearRenderTargets = false;
    }
    pass TemporalCopy
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Harmony_TemporalCopy;
        RenderTarget = SD_Harmony_TexStateB;
        ClearRenderTargets = false;
    }
    pass Apply
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Harmony;
    }
}
