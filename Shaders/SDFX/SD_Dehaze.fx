// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform int cTechnique <
    ui_type = "combo";
    ui_items = "Color\0Depth\0";
    ui_label = "Technique";
    ui_tooltip = "Color estimates atmospheric haze from scene colors without a depth buffer.\n"
                 "Depth limits haze removal to distant geometry, keeps foreground objects and UI untouched and protects the sky.\n"
                 "Depth requires the Generic Depth add-on. Use DisplayDepth.fx to verify depth alignment if Depth has no effect.";
> = 0;

uniform float cAmount <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Sets haze removal strength.\nCtrl+Click to enter values greater than 1.";
> = 0.50;

uniform float cTintRemoval <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Tint Removal";
    ui_tooltip = "0 restores contrast while keeping the haze tint.\n1 removes both hazy washout and color tint.";
> = 1.00;

uniform float cHighlightRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Highlight Rolloff";
    ui_tooltip = "Reduces the effect on bright surfaces and HDR highlights.";
> = 0.50;

uniform float cShadowRolloff <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Shadow Rolloff";
    ui_tooltip = "Reduces the effect in shadows.";
> = 0.00;

uniform float cDepthRange <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Depth Range";
    ui_tooltip = "Shifts the foreground distance threshold in Depth mode.\nLower values include closer haze and higher values focus on distant vistas.";
> = 0.50;

uniform bool cFreezeHaze <
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Freeze Haze";
    ui_tooltip = "Holds the current automatic haze estimate across camera moves.";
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

#ifndef RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN
    #define RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN 0
#endif
#ifndef RESHADE_DEPTH_INPUT_IS_REVERSED
    #define RESHADE_DEPTH_INPUT_IS_REVERSED 1
#endif
#ifndef RESHADE_DEPTH_INPUT_IS_MIRRORED
    #define RESHADE_DEPTH_INPUT_IS_MIRRORED 0
#endif
#ifndef RESHADE_DEPTH_INPUT_IS_LOGARITHMIC
    #define RESHADE_DEPTH_INPUT_IS_LOGARITHMIC 0
#endif
#ifndef RESHADE_DEPTH_MULTIPLIER
    #define RESHADE_DEPTH_MULTIPLIER 1
#endif
#ifndef RESHADE_DEPTH_INPUT_X_SCALE
    #define RESHADE_DEPTH_INPUT_X_SCALE 1
#endif
#ifndef RESHADE_DEPTH_INPUT_Y_SCALE
    #define RESHADE_DEPTH_INPUT_Y_SCALE 1
#endif
#ifndef RESHADE_DEPTH_INPUT_X_OFFSET
    #define RESHADE_DEPTH_INPUT_X_OFFSET 0
#endif
#ifndef RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET
    #define RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET 0
#endif
#ifndef RESHADE_DEPTH_INPUT_Y_OFFSET
    #define RESHADE_DEPTH_INPUT_Y_OFFSET 0
#endif
#ifndef RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET
    #define RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET 0
#endif
#ifndef RESHADE_DEPTH_LINEARIZATION_FAR_PLANE
    #define RESHADE_DEPTH_LINEARIZATION_FAR_PLANE 1000.0
#endif

// Keep coarse analysis targets near 270p-360p equivalent from 720p through 8K
#if BUFFER_HEIGHT <= 360
    #define SD_DEHAZE_SCALE 1
#elif BUFFER_HEIGHT <= 720
    #define SD_DEHAZE_SCALE 2
#elif BUFFER_HEIGHT <= 1440
    #define SD_DEHAZE_SCALE 4
#elif BUFFER_HEIGHT <= 2880
    #define SD_DEHAZE_SCALE 8
#else
    #define SD_DEHAZE_SCALE 16
#endif

#define SD_DEHAZE_WORK_W ((BUFFER_WIDTH  + SD_DEHAZE_SCALE - 1) / SD_DEHAZE_SCALE)
#define SD_DEHAZE_WORK_H ((BUFFER_HEIGHT + SD_DEHAZE_SCALE - 1) / SD_DEHAZE_SCALE)
#define SD_DEHAZE_WORK_RCP float2(1.0 / (float)(SD_DEHAZE_WORK_W), 1.0 / (float)(SD_DEHAZE_WORK_H))
#define SD_DEHAZE_UV_SCALE float2((float)(BUFFER_WIDTH) / (float)(SD_DEHAZE_WORK_W * SD_DEHAZE_SCALE), (float)(BUFFER_HEIGHT) / (float)(SD_DEHAZE_WORK_H * SD_DEHAZE_SCALE))

texture SD_Dehaze_TexAir64 < pooled = true; > { Width = 64; Height = 64; Format = RGBA16F; };
texture SD_Dehaze_TexAir8 < pooled = true; > { Width = 8; Height = 8; Format = RGBA16F; };
texture SD_Dehaze_TexAir1 < pooled = true; > { Width = 1; Height = 1; Format = RGBA16F; };
texture SD_Dehaze_TexDark64 < pooled = true; > { Width = 64; Height = 64; Format = RG16F; };
texture SD_Dehaze_TexDark8 < pooled = true; > { Width = 8; Height = 8; Format = RG16F; };
texture SD_Dehaze_TexDark1 < pooled = true; > { Width = 1; Height = 1; Format = RG16F; };
// FP32 retains the small variance and covariance used by the macro contrast gate
texture SD_Dehaze_TexWorkA < pooled = true; > { Width = SD_DEHAZE_WORK_W; Height = SD_DEHAZE_WORK_H; Format = RGBA32F; };
texture SD_Dehaze_TexWorkB < pooled = true; > { Width = SD_DEHAZE_WORK_W; Height = SD_DEHAZE_WORK_H; Format = RGBA32F; };

texture SD_Dehaze_TexStateA { Width = 4; Height = 1; Format = RGBA32F; };
texture SD_Dehaze_TexStateB { Width = 4; Height = 1; Format = RGBA32F; };

sampler sSD_Dehaze_Air64 { Texture = SD_Dehaze_TexAir64; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Dehaze_Air8 { Texture = SD_Dehaze_TexAir8; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Dehaze_Air1 { Texture = SD_Dehaze_TexAir1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Dehaze_Dark64 { Texture = SD_Dehaze_TexDark64; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Dehaze_Dark8 { Texture = SD_Dehaze_TexDark8; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Dehaze_Dark1 { Texture = SD_Dehaze_TexDark1; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Dehaze_WorkA { Texture = SD_Dehaze_TexWorkA; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Dehaze_WorkB { Texture = SD_Dehaze_TexWorkB; AddressU = CLAMP; AddressV = CLAMP; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler sSD_Dehaze_StateA { Texture = SD_Dehaze_TexStateA; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Dehaze_StateB { Texture = SD_Dehaze_TexStateB; AddressU = CLAMP; AddressV = CLAMP; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler sSD_Dehaze_Depth { Texture = ReShade::DepthBufferTex; AddressU = CLAMP; AddressV = CLAMP; MagFilter = POINT; MinFilter = POINT; MipFilter = POINT; };

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }
float Min3(float3 c) { return min(c.r, min(c.g, c.b)); }

// Smooth C2 algebraic knee bounded strictly below knee plus span
float C2Knee(float x, float knee, float span)
{
    float over = max(x - knee, 0.0);
    float t = min(over * rcp(max(span, 1e-30)), 1e8);
    return (over > 0.0) ? (knee + span * (t * rsqrt(1.0 + t * t))) : x;
}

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

float3 Bt2020ToBt709(float3 c)
{
    return float3(dot(c, float3( 1.6604910, -0.5876411, -0.0728499)),
                  dot(c, float3(-0.1245505,  1.1328999, -0.0083494)),
                  dot(c, float3(-0.0181508, -0.1005789,  1.1187297)));
}
#endif

#if !SD_IS_HDR
// Sign-preserving slope-matched sRGB transfer avoids the IEC shadow slope kink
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

float FetchLinearizedDepth(float2 uv)
{
    float sx = (RESHADE_DEPTH_INPUT_X_SCALE != 0) ? (float)RESHADE_DEPTH_INPUT_X_SCALE : 1.0;
    float sy = (RESHADE_DEPTH_INPUT_Y_SCALE != 0) ? (float)RESHADE_DEPTH_INPUT_Y_SCALE : 1.0;
    float2 tc = uv;
#if RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN
    tc.y = 1.0 - tc.y;
#endif
#if RESHADE_DEPTH_INPUT_IS_MIRRORED
    tc.x = 1.0 - tc.x;
#endif
    tc.x /= sx;
    tc.y /= sy;
#if RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET
    tc.x -= RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET * BUFFER_RCP_WIDTH;
#else
    tc.x -= RESHADE_DEPTH_INPUT_X_OFFSET / 2.000000001;
#endif
#if RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET
    tc.y += RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET * BUFFER_RCP_HEIGHT;
#else
    tc.y += RESHADE_DEPTH_INPUT_Y_OFFSET / 2.000000001;
#endif
    float depth = tex2Dlod(sSD_Dehaze_Depth, float4(tc, 0.0, 0.0)).x * RESHADE_DEPTH_MULTIPLIER;
#if RESHADE_DEPTH_INPUT_IS_LOGARITHMIC
    const float C = 0.01;
    depth = (exp(SanitizeFinite(depth, 0.0, 1.0) * log(C + 1.0)) - 1.0) / C;
#endif
#if RESHADE_DEPTH_INPUT_IS_REVERSED
    depth = 1.0 - depth;
#endif
    depth = SanitizeFinite(depth, 0.0, 1.0);
    float farPlane = max((float)(RESHADE_DEPTH_LINEARIZATION_FAR_PLANE), 1.0);
    return saturate(depth * rcp(max(farPlane - depth * (farPlane - 1.0), 1e-6)));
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

// Perceptual sqrt guide with smooth HDR ceiling keeps shadow and highlight edges evenly weighted in FP16
float PerceptualGuide(float y)
{
    return sqrt(C2Knee(max(y, 0.0), 1.5, 1.5));
}

// Monotonic foreground mask keeps close geometry and UI untouched without a fragile far-plane sky cliff
float EvalDepthMask(float z, float depthRange)
{
    float t = depthRange - 0.5;
    float s = (1.0 + 1.2 * t) * rcp(1.0 - 1.2 * t);
    return smoothstep(0.015 * s, 0.22 * s, z);
}

// Optical-depth exponent matches Beer-Lambert attenuation with C1-matched smooth Ctrl+Click overrange above 1
float EvalOpticalDepthGain(float amt)
{
    float a = min(amt, 1.0);
    float base = a * (1.20 - 0.10 * a);
    return (amt > 1.0) ? C2Knee(amt + 0.10, 1.10, 0.85) : base;
}

// Monotonic dark-channel transmission shared by coarse pass and full-res lower bound
float EvalTransmission(float d, float kOpt)
{
    // Smooth natural-albedo prior (0.14 linear, k=0.005) avoids blackening clean neutral concrete and gray walls
    float u = d - 0.14;
    float dEx = saturate((0.5 * (u + sqrt(u * u + 0.005)) - 0.008421936) * 1.172292944);
    float tFull = clamp(1.0 - 0.92 * dEx, 0.16, 1.0);
    return clamp(SafePow(tFull, kOpt), 0.16, 1.0);
}

// Smooth quartic Meng sky tolerance and bright-neutral guard protect skies, clouds and snow
float EvalSkyGuard(float3 pos, float3 airlight, float hiRoll, out float tolA)
{
    float3 invA = rcp(max(airlight, 1e-4));
    float3 normI = pos * invA;
    float3 dA = normI - 1.0;
    float diffA2 = dot(dA, dA) * (1.0 / 3.0);
    float kSky = 0.09 + 0.12 * hiRoll;
    float k2 = kSky * kSky;
    float ratio2 = k2 * rcp(max(diffA2, 1e-8));
    tolA = sqrt(1.0 + min(ratio2 * ratio2, 1e8));

    float bNorm = Max3(normI);
    float dNorm = Min3(normI);
    float skyBlue = smoothstep(0.84, 0.98, bNorm) * smoothstep(0.16, 0.45, bNorm - dNorm);
    float brightNeutral = smoothstep(0.86, 1.02, dNorm);
    return max(skyBlue, brightNeutral);
}

// Eleven paired bilinear taps evaluate a resolution-matched 21-texel box filter in one pass
float4 BoxFilter1D(sampler s, float2 uv, float2 axisStep)
{
    float4 acc = tex2Dlod(s, float4(uv, 0.0, 0.0));
    const float offs[5] = { 1.5, 3.5, 5.5, 7.5, 9.5 };
    [unroll]
    for (int i = 0; i < 5; ++i)
    {
        float2 d = axisStep * offs[i];
        acc += 2.0 * (tex2Dlod(s, float4(uv - d, 0.0, 0.0)) + tex2Dlod(s, float4(uv + d, 0.0, 0.0)));
    }
    return acc * (1.0 / 21.0);
}

// Positive ternary forces FXC strict lt so zero, negative and NaN cAmount all cull helper passes
void VS_SD_Dehaze_RT(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    position = (cAmount > 0.0) ? position : float4(2.0, 2.0, 0.0, 1.0);
}

// 64x64 stratified 2x2 patch grid estimates diffuse airlight and global dark-floor coverage
void PS_SD_Dehaze_Airlight64(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 rtAir : SV_Target0, out float2 rtDark : SV_Target1)
{
    int tech = clamp(cTechnique, 0, 1);
    float2 stepUv = float2(0.5 / 128.0, 0.5 / 128.0);
    float3 p[4];
    float zMin = 1.0;

    [unroll]
    for (int i = 0; i < 4; ++i)
    {
        float2 off = float2(((i & 1) != 0) ? stepUv.x : -stepUv.x, (i >= 2) ? stepUv.y : -stepUv.y);
        float2 uv = saturate(texcoord + off);
        float3 raw = SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(uv, 0.0, 0.0)).rgb, -65504.0, 65504.0);
        p[i] = max(ToLinearWork(raw), 0.0);
    }

#if !__RESHADE_PERFORMANCE_MODE__
    [branch]
#endif
    if (tech == 1)
    {
        [unroll]
        for (int j = 0; j < 4; ++j)
        {
            float2 off = float2(((j & 1) != 0) ? stepUv.x : -stepUv.x, (j >= 2) ? stepUv.y : -stepUv.y);
            zMin = min(zMin, FetchLinearizedDepth(saturate(texcoord + off)));
        }
    }

    float3 cSm = 0.25 * (p[0] + p[1] + p[2] + p[3]);
    float3 d0 = p[0] - cSm;
    float3 d1 = p[1] - cSm;
    float3 d2 = p[2] - cSm;
    float3 d3 = p[3] - cSm;
    float var = 0.25 * (dot(d0, d0) + dot(d1, d1) + dot(d2, d2) + dot(d3, d3));
    float dc = min(min(Min3(p[0]), Min3(p[1])), min(Min3(p[2]), Min3(p[3])));
    float Y = WorkLuma(cSm);

    // Smooth border taper rejects screen-edge HUD bars and vignettes
    float2 edge = smoothstep(0.0, 0.08, min(texcoord, 1.0 - texcoord));
    float wBorder = edge.x * edge.y;
    float wSmooth = rcp(1.0 + 30.0 * var * rcp(Y * Y + 0.01));
    // Soften near-clipped white clouds and reject HDR emissives or sun peaks above reference white
    float wHi = (1.0 - 0.70 * smoothstep(0.88, 1.05, Y)) * (1.0 - smoothstep(1.15, 1.65, Y));
    float cMax = max(Max3(cSm), 1e-6);
    float sat = (cMax - Min3(cSm)) * rcp(cMax);
    float satEx = max(sat - 0.35, 0.0);
    float wSat = rcp(1.0 + 28.0 * satEx * satEx);

    float dcCap = min(dc, 1.05);
    float yCap = min(Y, 1.05);
    float wDc = (dcCap * dcCap) * (yCap * yCap) * 64.0;
    float wDepth = (tech == 1) ? smoothstep(0.015, 0.15, zMin) : 1.0;
    float w = wBorder * wSmooth * wHi * wSat * wDc * wDepth;

    float yCapped = C2Knee(Y, 0.95, 0.15);
    float3 cCap = (Y > 1e-6) ? (cSm * (yCapped * rcp(max(Y, 1e-6)))) : cSm;
    rtAir = float4(SanitizeFinite(cCap * w, 0.0, 65504.0), SanitizeFinite(w, 0.0, 65504.0));
    // Normalized border-weighted dark coverage distinguishes globally fogged frames from clear scenes
    rtDark = float2(
        SanitizeFinite(exp(-14.0 * min(dc, 4.0)) * wBorder * 1.1814745, 0.0, 65504.0),
        (tech == 1) ? ((zMin < 0.999) ? 1.0 : 0.0) : 1.0
    );
}

void PS_SD_Dehaze_AirlightDown8(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 rtAir : SV_Target0, out float2 rtDark : SV_Target1)
{
    rtAir = Downsample8x8(sSD_Dehaze_Air64, texcoord, 1.0 / 64.0);
    rtDark = Downsample8x8(sSD_Dehaze_Dark64, texcoord, 1.0 / 64.0).xy;
}

void PS_SD_Dehaze_AirlightDown1(float4 vpos : SV_Position, float2 texcoord : TEXCOORD,
    out float4 rtAir : SV_Target0, out float2 rtDark : SV_Target1)
{
    rtAir = Downsample8x8(sSD_Dehaze_Air8, texcoord, 1.0 / 8.0);
    rtDark = Downsample8x8(sSD_Dehaze_Dark8, texcoord, 1.0 / 8.0).xy;
}

// 4x1 RGBA32F persistent temporal state machine for flicker-free airlight and global haze floor:
//   texel 0: (emaA.rgb, valid)
//   texel 1: (prevRawA.rgb, cutPending)
//   texel 2: (frameMod, tech, emaDarkCov, wGlobal in StateB)
//   texel 3: (effA.rgb, wLit) populated in TemporalCopy
float4 PS_SD_Dehaze_TemporalUpdate(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    // Clear valid flag while inactive (zero, negative or NaN) so re-enabling snaps cleanly
    [branch]
    if (SanitizeFinite(cAmount, 0.0, 65504.0) <= 0.0)
        return float4(0.0, 0.0, 0.0, 0.0);

    const float FRAME_MOD = 65536.0;

    float4 prev0 = tex2Dlod(sSD_Dehaze_StateB, float4(0.125, 0.5, 0.0, 0.0));
    float4 prev1 = tex2Dlod(sSD_Dehaze_StateB, float4(0.375, 0.5, 0.0, 0.0));
    float4 prev2 = tex2Dlod(sSD_Dehaze_StateB, float4(0.625, 0.5, 0.0, 0.0));

    bool histValid = all(prev0.rgb >= 0.0) && all(prev0.rgb <= 1.5)
        && all(prev1.rgb >= 0.0) && all(prev1.rgb <= 1.5)
        && (prev2.z >= 0.0 && prev2.z <= 1.5);
    float3 prevA = SanitizeFinite(prev0.rgb, 0.0, 1.5);
    float prevValid = (histValid && prev0.w >= 0.5 && prev0.w <= 1.5) ? 1.0 : 0.0;
    float3 prevRawA = SanitizeFinite(prev1.rgb, 0.0, 1.5);
    float prevCutPending = (prev1.w >= 0.5 && prev1.w <= 1.5) ? 1.0 : 0.0;
    float prevFrameMod = (prev2.x >= 0.0 && prev2.x <= FRAME_MOD) ? prev2.x : 0.0;
    float prevTech = (prev2.y >= -0.5 && prev2.y <= 2.5) ? prev2.y : -1.0;
    float prevDarkCov = SanitizeFinite(prev2.z, 0.0, 1.5);

    int tech = clamp(cTechnique, 0, 1);
    float curFrameMod = (float)(max(uFramecount, 0) & 65535);
    float holdTech = (prevValid >= 0.5) ? prevTech : (float)tech;

    float4 out0 = float4(prevA, prevValid);
    float4 out1 = float4(prevRawA, prevCutPending);
    float4 out2 = float4(curFrameMod, holdTech, prevDarkCov, 0.0);

    // Hold valid state during screenshot capture or when Freeze Haze is enabled
    [branch]
    if (!((uScreenshot || cFreezeHaze) && prevValid >= 0.5))
    {
        float4 air1 = tex2Dlod(sSD_Dehaze_Air1, float4(0.5, 0.5, 0.0, 0.0));
        float rawDarkCov = SanitizeFinite(tex2Dlod(sSD_Dehaze_Dark1, float4(0.5, 0.5, 0.0, 0.0)).x, 0.0, 1.5);
        float wSum = SanitizeFinite(air1.w, 0.0, 65504.0);

        [branch]
        if (wSum <= 1e-7)
        {
            float3 holdA = (prevValid >= 0.5) ? prevA : float3(0.85, 0.85, 0.85);
            out0 = float4(holdA, prevValid);
            out1 = float4(holdA, 0.0);
        }
        else
        {
            float3 rawA = SanitizeFinite(air1.rgb * rcp(wSum), 0.0, 1.5);
            float yA = WorkLuma(rawA);
            rawA = max(rawA, 0.65 * yA);

            float dtMs = (uFrametime >= 0.0 && uFrametime <= 10000.0) ? uFrametime : -1.0;
            float frameGap = curFrameMod - prevFrameMod;
            if (frameGap < 0.0)
                frameGap += FRAME_MOD;

            bool isReset = (prevValid < 0.5)
                || (uFramecount <= 1)
                || (abs(prevTech - (float)tech) > 0.5)
                || (dtMs > 500.0)
                || (dtMs < 0.0)
                || (frameGap > 2.5);

            // Two-frame confirmation catches hard camera cuts while rejecting single-frame flashes
            float jump = Max3(abs(rawA - prevRawA));
            bool bigChange = !isReset && (jump > 0.22);
            bool doSnap = isReset || (bigChange && prevCutPending >= 0.5);

            [branch]
            if (bigChange && !doSnap)
            {
                out0 = float4(prevA, 1.0);
                out1 = float4(prevRawA, 1.0);
            }
            else
            {
                float3 newA = rawA;
                float newDarkCov = rawDarkCov;
                if (!doSnap)
                {
                    float dtSec = clamp(dtMs * 0.001, 0.0005, 0.5);
                    float alpha = 1.0 - exp(-dtSec * (1.0 / 0.75));
                    newA = prevA + alpha * (rawA - prevA);
                    newDarkCov = prevDarkCov + alpha * (rawDarkCov - prevDarkCov);
                }
                out0 = float4(newA, 1.0);
                out1 = float4(rawA, 0.0);
                out2 = float4(curFrameMod, (float)tech, newDarkCov, 0.0);
            }
        }
    }

    if (texcoord.x < 0.25) return out0;
    if (texcoord.x < 0.50) return out1;
    if (texcoord.x < 0.75) return out2;
    return float4(0.0, 0.0, 0.0, 0.0);
}

float4 PS_SD_Dehaze_TemporalCopy(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 st = tex2Dlod(sSD_Dehaze_StateA, float4(texcoord, 0.0, 0.0));
    bool active = SanitizeFinite(cAmount, 0.0, 65504.0) > 0.0;

    // Resolve global haze floor into StateB texel 2.w and Tint Removal airlight into texel 3 once per frame
    [branch]
    if (active && texcoord.x >= 0.50)
    {
        if (texcoord.x < 0.75)
        {
            st.w = 1.0 - smoothstep(0.025, 0.10, SanitizeFinite(st.z, 0.0, 1.5));
        }
        else
        {
            float4 s0 = tex2Dlod(sSD_Dehaze_StateA, float4(0.125, 0.5, 0.0, 0.0));
            float3 rawA = SanitizeFinite(s0.rgb, 0.0, 1.5);
            float yA = WorkLuma(rawA);
            float tintRem = SanitizeFinite(cTintRemoval, 0.0, 1.0);
            float3 effA = lerp(float3(yA, yA, yA), rawA, tintRem);
            float y2 = yA * yA;
            int tech = clamp(cTechnique, 0, 1);
            float depthCov = (tech == 1) ? SanitizeFinite(tex2Dlod(sSD_Dehaze_Dark1, float4(0.5, 0.5, 0.0, 0.0)).y, 0.0, 1.0) : 1.0;
            float wDepthValid = (tech == 1) ? saturate(depthCov * 500.0) : 1.0;
            float wLit = (s0.w >= 0.5) ? (y2 * rcp(y2 + 0.0025) * wDepthValid) : 0.0;
            st = float4(max(effA, 1e-4), wLit);
        }
    }

    return st;
}

// Downsample perceptual luma guide, normalized dark channel and highlight protection
float4 PS_SD_Dehaze_WorkPrepass(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float hiRoll = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float4 airInfo = tex2Dlod(sSD_Dehaze_StateB, float4(0.875, 0.5, 0.0, 0.0));
    float3 airlight = max(SanitizeFinite(airInfo.rgb, 1e-4, 1.5), 1e-4);
    float3 invA = rcp(airlight);

    float2 rcpBuf = float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
    float2 uvCenter = ((float2(int2(vpos.xy)) + 0.5) * (float)(SD_DEHAZE_SCALE)) * rcpBuf;

    float3 avgPos = 0.0;
    float dMin = 65504.0;

#if SD_DEHAZE_SCALE >= 2
    float2 subOff = (0.25 * (float)(SD_DEHAZE_SCALE)) * rcpBuf;
    [unroll]
    for (int i = 0; i < 4; ++i)
    {
        float2 uv = saturate(uvCenter + float2(((i & 1) != 0) ? subOff.x : -subOff.x, (i >= 2) ? subOff.y : -subOff.y));
        float3 raw = SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(uv, 0.0, 0.0)).rgb, -65504.0, 65504.0);
        float3 pos = max(ToLinearWork(raw), 0.0);
        avgPos += pos;
        dMin = min(dMin, Min3(pos * invA));
    }
    avgPos *= 0.25;
#else
    float3 raw = SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(saturate(uvCenter), 0.0, 0.0)).rgb, -65504.0, 65504.0);
    avgPos = max(ToLinearWork(raw), 0.0);
    dMin = Min3(avgPos * invA);
#endif

    float guideOut = PerceptualGuide(WorkLuma(avgPos));
    float tolA;
    float skyGuard = EvalSkyGuard(avgPos, airlight, hiRoll, tolA);
    float skyLift = max(skyGuard, 1.0 - rcp(min(tolA, 64.0)));

    return float4(guideOut, saturate(dMin), skyLift, 0.0);
}

// Separable horizontal dark-channel erosion plus 5x5 local deviation tracker for flat-surface rejection
float4 PS_SD_Dehaze_DarkMinH(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    int2 pos = int2(vpos.xy);
    int2 last = int2(SD_DEHAZE_WORK_W, SD_DEHAZE_WORK_H) - 1;
    float4 center = tex2Dfetch(sSD_Dehaze_WorkA, clamp(pos, int2(0, 0), last));

    int stepPx = max((int)round((float)(SD_DEHAZE_WORK_H) * (1.0 / 270.0)), 1);
    float dMin = center.y;
    float devH = 0.0;

    [unroll]
    for (int k = -3; k <= 3; ++k)
    {
        if (k == 0)
            continue;
        float2 nb = tex2Dfetch(sSD_Dehaze_WorkA, clamp(pos + int2(k * stepPx, 0), int2(0, 0), last)).xy;
        float dUse = lerp(nb.y, 1.0, smoothstep(0.22, 0.38, center.x - nb.x));
        dMin = min(dMin, dUse);
        if (abs(k) <= 2)
            devH = max(devH, abs(nb.x - center.x));
    }

    return float4(center.x, dMin, center.z, devH);
}

// Separable vertical erosion, coarse transmission and guided filter moments
float4 PS_SD_Dehaze_DarkMinV(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    int2 pos = int2(vpos.xy);
    int2 last = int2(SD_DEHAZE_WORK_W, SD_DEHAZE_WORK_H) - 1;
    float4 center = tex2Dfetch(sSD_Dehaze_WorkB, clamp(pos, int2(0, 0), last));

    int stepPx = max((int)round((float)(SD_DEHAZE_WORK_H) * (1.0 / 270.0)), 1);
    float dMin = center.y;
    float dev5 = center.w;

    [unroll]
    for (int k = -3; k <= 3; ++k)
    {
        if (k == 0)
            continue;
        float4 nb = tex2Dfetch(sSD_Dehaze_WorkB, clamp(pos + int2(0, k * stepPx), int2(0, 0), last));
        float dUse = lerp(nb.y, 1.0, smoothstep(0.22, 0.38, center.x - nb.x));
        dMin = min(dMin, dUse);
        if (abs(k) <= 2)
            dev5 = max(dev5, max(nb.w, abs(nb.x - center.x)));
    }

    float amt = SanitizeFinite(cAmount, 0.0, 65504.0);
    float wLit = SanitizeFinite(tex2Dlod(sSD_Dehaze_StateB, float4(0.875, 0.5, 0.0, 0.0)).w, 0.0, 1.0);
    float kOpt = EvalOpticalDepthGain(amt) * wLit;

    float wGlobal = SanitizeFinite(tex2Dlod(sSD_Dehaze_StateB, float4(0.625, 0.5, 0.0, 0.0)).w, 0.0, 1.0);
    // Reject flat uniform surfaces unless the entire frame sits on a lifted fog floor
    float wLocal = max(wGlobal, smoothstep(0.0008, 0.0030, dev5));
    float tCoarse = 1.0;
    if (kOpt * wLocal > 0.0)
    {
        float tRaw = EvalTransmission(dMin, kOpt * wLocal);
        tCoarse = lerp(tRaw, 1.0, center.z);
    }

    // Center the guide before computing the second moments
    float gc = center.x - 0.65;
    return float4(gc, tCoarse, gc * gc, gc * tCoarse);
}

// Horizontal guided moment blur
float4 PS_SD_Dehaze_BoxBlurH(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float workScale = max((float)(SD_DEHAZE_WORK_H) * (1.0 / 270.0), 0.5);
    return BoxFilter1D(sSD_Dehaze_WorkA, texcoord, float2(workScale * SD_DEHAZE_WORK_RCP.x, 0.0));
}

// Vertical moment average, ridge solve and macro haze-contrast gate
float4 PS_SD_Dehaze_GuidedSolveV(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float workScale = max((float)(SD_DEHAZE_WORK_H) * (1.0 / 270.0), 0.5);
    float4 m = BoxFilter1D(sSD_Dehaze_WorkB, texcoord, float2(0.0, workScale * SD_DEHAZE_WORK_RCP.y));

    float varG = max(m.z - m.x * m.x, 0.0);
    float covGt = m.w - m.x * m.y;
    float a = covGt * rcp(varG + 0.001);
    float b = m.y - a * m.x;

    // Macro contrast gate suppresses high-frequency grain on clear walls while keeping hazy terrain and silhouettes active
    float stdG = sqrt(varG);
    float wGlobal = SanitizeFinite(tex2Dlod(sSD_Dehaze_StateB, float4(0.625, 0.5, 0.0, 0.0)).w, 0.0, 1.0);
    float wMacro = max(wGlobal, smoothstep(0.0055, 0.0105, stdG));
    a *= wMacro;
    b = lerp(1.0, b, wMacro);

    return float4(SanitizeFinite(a, -32.0, 32.0), SanitizeFinite(b, -32.0, 32.0), 0.0, 0.0);
}

float4 PS_SD_Dehaze_CoeffBlurH(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float workScale = max((float)(SD_DEHAZE_WORK_H) * (1.0 / 270.0), 0.5);
    return BoxFilter1D(sSD_Dehaze_WorkA, texcoord, float2(workScale * SD_DEHAZE_WORK_RCP.x, 0.0));
}

float4 PS_SD_Dehaze_CoeffBlurV(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float workScale = max((float)(SD_DEHAZE_WORK_H) * (1.0 / 270.0), 0.5);
    return BoxFilter1D(sSD_Dehaze_WorkB, texcoord, float2(0.0, workScale * SD_DEHAZE_WORK_RCP.y));
}

float4 PS_SD_Dehaze(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float amt = SanitizeFinite(cAmount, 0.0, 65504.0);

    [branch]
    if (amt <= 0.0)
        return src;

    float3 safeSrc = SanitizeFinite(src.rgb, -65504.0, 65504.0);
    int tech = clamp(cTechnique, 0, 1);

    // Exact foreground and UI bypass in Depth mode skips all color math on untouched pixels
    float depthMask = 1.0;
#if !__RESHADE_PERFORMANCE_MODE__
    [branch]
#endif
    if (tech == 1)
    {
        depthMask = EvalDepthMask(FetchLinearizedDepth(texcoord), SanitizeFinite(cDepthRange, 0.0, 1.0));
        [branch]
        if (depthMask <= 0.0)
            return float4(safeSrc, src.a);
    }

    float4 airInfo = tex2Dlod(sSD_Dehaze_StateB, float4(0.875, 0.5, 0.0, 0.0));
    float wLit = SanitizeFinite(airInfo.w, 0.0, 1.0);
    [branch]
    if (wLit <= 1e-6)
        return float4(safeSrc, src.a);

    float3 workLin = ToLinearWork(safeSrc);

    // Any non-positive channel yields dPx = 0 and tBound = 1, so bypass early for pure black, primaries and negative scRGB
    [branch]
    if (Min3(workLin) <= 0.0)
        return float4(safeSrc, src.a);

    float3 airlight = max(SanitizeFinite(airInfo.rgb, 1e-4, 1.5), 1e-4);
    float yPos = WorkLuma(workLin);
    float yAir = WorkLuma(airlight);
    float hiRoll = SanitizeFinite(cHighlightRolloff, 0.0, 1.0);
    float shRoll = SanitizeFinite(cShadowRolloff, 0.0, 1.0);
    float kOpt = EvalOpticalDepthGain(amt) * wLit;
    float dPx = Min3(workLin * rcp(airlight));
    float tBound = EvalTransmission(dPx, kOpt);

    // Fast Guided Filter upsampling aligns coarse transmission to native-resolution edges
    float2 ab = tex2Dlod(sSD_Dehaze_WorkA, float4(texcoord * SD_DEHAZE_UV_SCALE, 0.0, 0.0)).xy;
    float tEff = max(clamp(ab.x * (PerceptualGuide(yPos) - 0.65) + ab.y, 0.16, 1.0), tBound);

    float tolA;
    float skyGuard = EvalSkyGuard(workLin, airlight, hiRoll, tolA);
    tEff = lerp(min(1.0, tEff * tolA), 1.0, skyGuard);
    tEff = lerp(1.0, tEff, depthMask);

    if (shRoll > 0.0)
    {
        float shW = smoothstep(0.0, 0.10 + 0.30 * shRoll, yPos);
        tEff = lerp(1.0, tEff, 1.0 - shRoll * (1.0 - shW));
    }

#if !SD_IS_HDR
    float wHi = 1.0 - hiRoll * smoothstep(0.85, 1.0, yPos);
    tEff = lerp(1.0, tEff, wHi);
#endif

    // Smooth HDR highlight rolloff keeps bright speculars and sun peaks above reference white intact
    float overHi = max(yPos - max(yAir, 0.85), 0.0);
    float wHdr = rcp(1.0 + (0.8 + 2.4 * hiRoll) * overHi * overHi);
    tEff = lerp(1.0, tEff, wHdr);

    [branch]
    if (tEff >= 0.9999)
        return float4(safeSrc, src.a);

    // Koschmieder inversion J = I + (I - A) * (1/t - 1) with C2 shadow floor and bounded HDR lift
    float veilGain = rcp(max(tEff, 0.16)) - 1.0;
    float3 delta = (workLin - airlight) * veilGain;
    float3 posD = max(delta, 0.0);
    float3 negD = max(-delta, 0.0);

    float3 capPos = max(0.45 * airlight * (1.0 - 0.65 * hiRoll), 1e-4);
    float3 posSafe = posD * rcp(1.0 + posD * rcp(capPos));

    // Smooth C2 shadow cut ceiling prevents hard clipping to pure black and Mach bands in deep mist
    float3 cutFrac = negD * rcp(max(workLin, 1e-12));
    float3 cutSafe = float3(
        C2Knee(cutFrac.r, 0.85, 0.11),
        C2Knee(cutFrac.g, 0.85, 0.11),
        C2Knee(cutFrac.b, 0.85, 0.11));

    float3 outLin = workLin * (1.0 - cutSafe) + posSafe;

    return float4(FromLinearWork(outLin), src.a);
}

technique SD_Dehaze <
    ui_label = "SD Dehaze";
    ui_tooltip = "Removes atmospheric haze and restores distant contrast while preserving foreground neutral tones and highlights.";
>
{
    pass Airlight64
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_Airlight64;
        RenderTarget0 = SD_Dehaze_TexAir64;
        RenderTarget1 = SD_Dehaze_TexDark64;
    }
    pass AirlightDown8
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_AirlightDown8;
        RenderTarget0 = SD_Dehaze_TexAir8;
        RenderTarget1 = SD_Dehaze_TexDark8;
    }
    pass AirlightDown1
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_AirlightDown1;
        RenderTarget0 = SD_Dehaze_TexAir1;
        RenderTarget1 = SD_Dehaze_TexDark1;
    }
    pass TemporalUpdate
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Dehaze_TemporalUpdate;
        RenderTarget = SD_Dehaze_TexStateA;
        ClearRenderTargets = false;
    }
    pass TemporalCopy
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Dehaze_TemporalCopy;
        RenderTarget = SD_Dehaze_TexStateB;
        ClearRenderTargets = false;
    }
    pass WorkPrepass
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_WorkPrepass;
        RenderTarget = SD_Dehaze_TexWorkA;
    }
    pass DarkMinH
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_DarkMinH;
        RenderTarget = SD_Dehaze_TexWorkB;
    }
    pass DarkMinV
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_DarkMinV;
        RenderTarget = SD_Dehaze_TexWorkA;
    }
    pass BoxBlurH
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_BoxBlurH;
        RenderTarget = SD_Dehaze_TexWorkB;
    }
    pass GuidedSolveV
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_GuidedSolveV;
        RenderTarget = SD_Dehaze_TexWorkA;
    }
    pass CoeffBlurH
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_CoeffBlurH;
        RenderTarget = SD_Dehaze_TexWorkB;
    }
    pass CoeffBlurV
    {
        VertexShader = VS_SD_Dehaze_RT;
        PixelShader = PS_SD_Dehaze_CoeffBlurV;
        RenderTarget = SD_Dehaze_TexWorkA;
    }
    pass Apply
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Dehaze;
    }
}
