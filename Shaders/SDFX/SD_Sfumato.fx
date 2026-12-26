// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform int cTechnique <
    ui_type = "combo";
    ui_items = "Color\0Hybrid\0Depth\0";
    ui_label = "Technique";
    ui_tooltip = "Color blends both 3D contours and surface detail.\nHybrid keeps full strength on 3D contours and half strength on surface detail.\nDepth limits blending to 3D contours.\nHybrid and Depth require the Generic Depth add-on. Use DisplayDepth.fx to verify depth alignment if Depth has no effect.";
> = 0;

uniform float cAmount <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Sets edge blending strength.";
> = 0.50;

uniform float cRadius <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Radius";
    ui_tooltip = "Sets the stroke length along edges relative to screen height.";
> = 0.50;

uniform float cThreshold <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Threshold";
    ui_tooltip = "Sets the minimum edge strength to blend.\nLower values include finer detail and aliasing.";
> = 0.50;

#define SD_IS_HDR (BUFFER_COLOR_SPACE == 2 || BUFFER_COLOR_SPACE == 3 || BUFFER_COLOR_SPACE == 4)

// 8/10-bit SDR backbuffers are already finite in [0, 1], matching ToWorkSignal identically
#if !SD_IS_HDR && defined(BUFFER_COLOR_BIT_DEPTH) && (BUFFER_COLOR_BIT_DEPTH <= 10)
    #define SD_SFUMATO_USE_PREPASS 0
#else
    #define SD_SFUMATO_USE_PREPASS 1
#endif

// Cap pooled analysis targets at 1080p equivalent through 8K while 2x2 block passes keep 1-px edge energy
#if BUFFER_HEIGHT <= 2160
    #define SD_SFUMATO_SCALE 2
#else
    #define SD_SFUMATO_SCALE 4
#endif
#define SD_SFUMATO_STEP (SD_SFUMATO_SCALE / 2)
#define SD_SFUMATO_WORK_W ((BUFFER_WIDTH  + SD_SFUMATO_SCALE - 1) / SD_SFUMATO_SCALE)
#define SD_SFUMATO_WORK_H ((BUFFER_HEIGHT + SD_SFUMATO_SCALE - 1) / SD_SFUMATO_SCALE)
#define SD_SFUMATO_WORK_RCP float2(1.0 / (float)(SD_SFUMATO_WORK_W), 1.0 / (float)(SD_SFUMATO_WORK_H))
#define SD_SFUMATO_UV_SCALE float2((float)(BUFFER_WIDTH) / (float)(SD_SFUMATO_WORK_W * SD_SFUMATO_SCALE), (float)(BUFFER_HEIGHT) / (float)(SD_SFUMATO_WORK_H * SD_SFUMATO_SCALE))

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

// Pass targets (TexB/TexC downscaled RGBA16F; TexA full-res RGBA16F only when Prepass is active):
//   DepthRaw:     TexB.xy   = 2x2 block max (lap1, lap2)
//   DepthDilateH: TexC.xy   = 3-tap horizontal max (max1, max2)
//   Prepass:      TexA.rgb  = uC.rgb (skipped on 8/10-bit SDR UNORM backbuffers)
//   Structure:    TexB.rgba = 2x2 average (trace, c2, s2) + depthW
//   Smooth:       TexC.rgba = (wOrient * cos2phi, wOrient * sin2phi, edgeMask, 0)
#if SD_SFUMATO_USE_PREPASS
texture SD_Sfumato_TexA < pooled = true; > { Width = BUFFER_WIDTH; Height = BUFFER_HEIGHT; Format = RGBA16F; };
sampler sSD_Sfumato_A { Texture = SD_Sfumato_TexA; AddressU = CLAMP; AddressV = CLAMP; };
#endif
texture SD_Sfumato_TexB < pooled = true; > { Width = SD_SFUMATO_WORK_W; Height = SD_SFUMATO_WORK_H; Format = RGBA16F; };
texture SD_Sfumato_TexC < pooled = true; > { Width = SD_SFUMATO_WORK_W; Height = SD_SFUMATO_WORK_H; Format = RGBA16F; };
sampler sSD_Sfumato_B { Texture = SD_Sfumato_TexB; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Sfumato_C { Texture = SD_Sfumato_TexC; AddressU = CLAMP; AddressV = CLAMP; };
sampler sSD_Sfumato_Depth { Texture = ReShade::DepthBufferTex; AddressU = CLAMP; AddressV = CLAMP; MagFilter = POINT; MinFilter = POINT; MipFilter = POINT; };

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

#if SD_SFUMATO_USE_PREPASS
float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }
#endif

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }

#if SD_IS_HDR
// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float3 SafePow(float3 x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : float3(0.0, 0.0, 0.0); }
#endif

// ITU-R BT.709 and BT.2020 matrices (D65 white point)
#if BUFFER_COLOR_SPACE == 2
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

// Linear BT.2020 working light normalized to reference white
float3 ToLinearWork(float3 c)
{
#if BUFFER_COLOR_SPACE == 2   // scRGB
    return Bt709ToBt2020(c * (80.0 / max((float)(SD_REFERENCE_WHITE), 1.0)));
#elif BUFFER_COLOR_SPACE == 3 // HDR10 (PQ)
    float3 p = SafePow(saturate(c), 1.0 / 78.84375);
    float3 lin = SafePow(max(p - 0.8359375, 0.0) / max(18.8515625 - 18.6875 * p, 1e-6), 1.0 / 0.1593017578125);
    return lin * (10000.0 / max((float)(SD_REFERENCE_WHITE), 1.0));
#else                         // HLG (0.265 scene light matches BT.2408 reference white)
    float3 e = saturate(c);
    float3 scene = e <= 0.5
        ? e * e * (1.0 / 3.0)
        : (exp((e - 0.55991073) / 0.17883277) + 0.28466892) * (1.0 / 12.0);
    return scene * (1.0 / 0.265);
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
#else                         // HLG
    float3 scene = saturate(l * 0.265);
    return scene <= (1.0 / 12.0)
        ? sqrt(3.0 * scene)
        : 0.17883277 * log(max(12.0 * scene - 0.28466892, 1e-7)) + 0.55991073;
#endif
}
#endif

#if SD_SFUMATO_USE_PREPASS
// C1 perceptual compression above 1.0; 2.99609375 cap stays below 3.0 after RGBA16F rounding
float3 CompressSignal(float3 s)
{
    float3 a = abs(s);
    float3 d = max(a - 1.0, 0.0);
    float3 y = min(1.0 + d * rcp(1.0 + 0.5 * d), 2.99609375);
    return (a <= 1.0) ? s : ((s >= 0.0) ? y : -y);
}

// 1.999 cap prevents division by zero at the a = 3.0 asymptote during rational inversion
float3 DecompressSignal(float3 u)
{
    float3 a = abs(u);
    float3 d = min(max(a - 1.0, 0.0), 1.999);
    float3 y = 1.0 + d * rcp(1.0 - 0.5 * d);
    return (a <= 1.0) ? u : ((u >= 0.0) ? y : -y);
}

// SDR works directly in sRGB signal space without redundant SrgbToLinear/LinearToSrgb round-trips
float3 ToWorkSignal(float3 c)
{
    float3 safeRgb = SanitizeFinite(c, -65504.0, 65504.0);
#if SD_IS_HDR
    return CompressSignal(LinearToSrgb(ToLinearWork(safeRgb)));
#else
    return CompressSignal(safeRgb);
#endif
}

float3 FromWorkSignal(float3 u)
{
#if SD_IS_HDR
    return FromLinearWork(SrgbToLinear(DecompressSignal(u)));
#else
    return DecompressSignal(u);
#endif
}
#endif

// Mirrors ReShade::GetLinearizedDepth coordinate mapping while precomputing affine steps once per pixel
void MapDepthCoords(float2 uv, out float2 tc, out float2 stepX, out float2 stepY)
{
    float sx = (RESHADE_DEPTH_INPUT_X_SCALE != 0) ? (float)RESHADE_DEPTH_INPUT_X_SCALE : 1.0;
    float sy = (RESHADE_DEPTH_INPUT_Y_SCALE != 0) ? (float)RESHADE_DEPTH_INPUT_Y_SCALE : 1.0;
    tc = uv;
#if RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN
    tc.y = 1.0 - tc.y;
    float dirY = -1.0;
#else
    float dirY = 1.0;
#endif
#if RESHADE_DEPTH_INPUT_IS_MIRRORED
    tc.x = 1.0 - tc.x;
    float dirX = -1.0;
#else
    float dirX = 1.0;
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
    stepX = float2(dirX * BUFFER_RCP_WIDTH / sx, 0.0);
    stepY = float2(0.0, dirY * BUFFER_RCP_HEIGHT / sy);
}

float FetchDisparity(float2 tc)
{
    float depth = tex2Dlod(sSD_Sfumato_Depth, float4(tc, 0.0, 0.0)).x * RESHADE_DEPTH_MULTIPLIER;
#if RESHADE_DEPTH_INPUT_IS_LOGARITHMIC
    const float C = 0.01;
    depth = (exp(SanitizeFinite(depth, 0.0, 1.0) * log(C + 1.0)) - 1.0) / C;
#endif
#if !RESHADE_DEPTH_INPUT_IS_REVERSED
    depth = 1.0 - depth;
#endif
    return SanitizeFinite(depth, 0.0, 1.0);
}

// 8e-6 floor suppresses D16/D24 quantization noise while preserving distant silhouettes; 4e-5 guards empty buffers
float RelLap(float dc, float d0, float d1)
{
    return max(abs(d0 + d1 - 2.0 * dc) - 8e-6, 0.0) * rcp(max(dc, max(d0, d1)) + 4e-5);
}

float3 FetchWorkRgb(int2 pos)
{
#if SD_SFUMATO_SCALE == 4
    // A bilinear sample at the block center covers all four native pixels
    float2 uv = (float2(pos) + 1.0) * float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
#if SD_SFUMATO_USE_PREPASS
    return tex2Dlod(sSD_Sfumato_A, float4(uv, 0.0, 0.0)).rgb;
#else
    return tex2Dlod(ReShade::BackBuffer, float4(uv, 0.0, 0.0)).rgb;
#endif
#else
    int2 p = clamp(pos, int2(0, 0), int2(BUFFER_WIDTH - 1, BUFFER_HEIGHT - 1));
#if SD_SFUMATO_USE_PREPASS
    return tex2Dfetch(sSD_Sfumato_A, p).rgb;
#else
    return tex2Dfetch(ReShade::BackBuffer, p).rgb;
#endif
#endif
}

// Di Zenzo multichannel structure tensor keeps isoluminant chroma edges oriented in linear double-angle form
float3 EvalPixelStructure(float3 ul, float3 u, float3 ur, float3 l, float3 c, float3 r, float3 dl, float3 d, float3 dr)
{
    // Weber-weighted normalization preserves shadowed edges without amplifying dark compression noise
    float3 peakCross = max(abs(c), max(max(abs(l), abs(r)), max(abs(u), abs(d))));
    float3 peakDiag = max(max(abs(ul), abs(ur)), max(abs(dl), abs(dr)));
    float3 peak3 = max(peakCross, peakDiag);
    float scale = 0.25 * rcp(0.28 + 0.72 * Max3(peak3));

    // Sobel scaled so a unit single-channel step reads 1.0 (sqrt(3) on achromatic white) on both adjacent pixels
    float3 gx = (2.0 * (r - l) + (ur - ul) + (dr - dl)) * scale;
    float3 gy = (2.0 * (d - u) + (dl - ul) + (dr - ur)) * scale;

    float jxx = dot(gx, gx);
    float jyy = dot(gy, gy);
    float jxy = dot(gx, gy);
    float trace = sqrt(jxx + jyy);
    float invT = (trace > 1e-6) ? rcp(max(trace, 1e-6)) : 0.0;
    return float3(trace, (jxx - jyy) * invT, (2.0 * jxy) * invT);
}

// Minor eigenvector from double-angle vector (c2, s2); preserves prevDir when orientation collapses
float2 AlignTangent(float2 v, float2 prevDir)
{
    float len2 = dot(v, v);
    float r = sqrt(len2);
    float2 g = (v.x >= 0.0) ? float2(v.x + r, v.y) : float2(v.y, r - v.x);
    float gLen2 = dot(g, g);
    float2 t = float2(-g.y, g.x) * rsqrt(max(gLen2, 1e-20));
    float2 aligned = (dot(t, prevDir) < 0.0) ? -t : t;
    return (len2 > 1e-12 && gLen2 > 1e-20) ? aligned : prevDir;
}

// Positive ternary forces FXC strict lt so zero, negative and NaN cAmount cull helper passes
void VS_SD_Sfumato_Depth(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    bool active = (cAmount > 0.0) && (clamp(cTechnique, 0, 2) != 0);
    position = active ? position : float4(2.0, 2.0, 0.0, 1.0);
}

void VS_SD_Sfumato_RT(in uint id : SV_VertexID, out float4 position : SV_Position, out float2 texcoord : TEXCOORD)
{
    PostProcessVS(id, position, texcoord);
    position = (cAmount > 0.0) ? position : float4(2.0, 2.0, 0.0, 1.0);
}

// Keep depth point-sampled so thin silhouettes survive the wider analysis grid
float2 DepthLaplacians(int2 base)
{
    float2 uv00 = (float2(base) + 0.5) * float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
    float2 tc00, dx, dy;
    MapDepthCoords(uv00, tc00, dx, dy);
    dx *= (float)(SD_SFUMATO_STEP);
    dy *= (float)(SD_SFUMATO_STEP);

    float2 tc01 = tc00 + dy;
    float2 tc10 = tc00 + dx;

    float dm2_0 = FetchDisparity(tc00 - 2.0 * dx);
    float dm1_0 = FetchDisparity(tc00 - dx);
    float d00   = FetchDisparity(tc00);
    float d10   = FetchDisparity(tc10);
    float d20   = FetchDisparity(tc00 + 2.0 * dx);
    float d30   = FetchDisparity(tc00 + 3.0 * dx);

    float dm2_1 = FetchDisparity(tc01 - 2.0 * dx);
    float dm1_1 = FetchDisparity(tc01 - dx);
    float d01   = FetchDisparity(tc01);
    float d11   = FetchDisparity(tc01 + dx);
    float d21   = FetchDisparity(tc01 + 2.0 * dx);
    float d31   = FetchDisparity(tc01 + 3.0 * dx);

    float d0_m2 = FetchDisparity(tc00 - 2.0 * dy);
    float d0_m1 = FetchDisparity(tc00 - dy);
    float d02   = FetchDisparity(tc00 + 2.0 * dy);
    float d03   = FetchDisparity(tc00 + 3.0 * dy);

    float d1_m2 = FetchDisparity(tc10 - 2.0 * dy);
    float d1_m1 = FetchDisparity(tc10 - dy);
    float d12   = FetchDisparity(tc10 + 2.0 * dy);
    float d13   = FetchDisparity(tc10 + 3.0 * dy);

    float lap1 = max(max(RelLap(d00, dm1_0, d10), RelLap(d00, d0_m1, d01)),
                     max(RelLap(d10, d00,   d20), RelLap(d10, d1_m1, d11)));
    lap1 = max(lap1, max(max(RelLap(d01, dm1_1, d11), RelLap(d01, d00,   d02)),
                         max(RelLap(d11, d01,   d21), RelLap(d11, d10,   d12))));

    float lap2 = max(max(RelLap(d00, dm2_0, d20), RelLap(d00, d0_m2, d02)),
                     max(RelLap(d10, dm1_0, d30), RelLap(d10, d1_m2, d12)));
    lap2 = max(lap2, max(max(RelLap(d01, dm2_1, d21), RelLap(d01, d0_m1, d03)),
                         max(RelLap(d11, dm1_1, d31), RelLap(d11, d1_m1, d13))));

    return float2(lap1, lap2);
}

float4 PS_SD_Sfumato_DepthRaw(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    int2 base = int2(vpos.xy) * SD_SFUMATO_SCALE;
#if SD_SFUMATO_SCALE == 4
    float2 m = 0.0;
    [loop]
    for (int i = 0; i < 4; ++i)
        m = max(m, DepthLaplacians(base + int2(i & 1, i >> 1)));
#else
    float2 m = DepthLaplacians(base);
#endif
    return float4(m, 0.0, 0.0);
}

float4 PS_SD_Sfumato_DepthDilateH(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    int2 pos = int2(vpos.xy);
    int2 last = int2(SD_SFUMATO_WORK_W, SD_SFUMATO_WORK_H) - 1;
    float2 m = 0.0;

    [unroll]
    for (int dx = -1; dx <= 1; ++dx)
        m = max(m, tex2Dfetch(sSD_Sfumato_B, clamp(pos + int2(dx, 0), int2(0, 0), last)).xy);

    return float4(m, 0.0, 0.0);
}

#if SD_SFUMATO_USE_PREPASS
float4 PS_SD_Sfumato_Prepass(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    int2 pos = clamp(int2(vpos.xy), int2(0, 0), int2(BUFFER_WIDTH, BUFFER_HEIGHT) - 1);
    return float4(ToWorkSignal(tex2Dfetch(ReShade::BackBuffer, pos).rgb), 0.0);
}
#endif

// Averages four Di Zenzo tensors per 2x2 block to preserve 1-px edge energy at analysis resolution
float4 PS_SD_Sfumato_Structure(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    int2 wpos = int2(vpos.xy);
    int2 base = wpos * SD_SFUMATO_SCALE;

    float3 a0 = FetchWorkRgb(base + int2(-1, -1) * SD_SFUMATO_STEP);
    float3 a1 = FetchWorkRgb(base + int2( 0, -1) * SD_SFUMATO_STEP);
    float3 a2 = FetchWorkRgb(base + int2( 1, -1) * SD_SFUMATO_STEP);
    float3 a3 = FetchWorkRgb(base + int2( 2, -1) * SD_SFUMATO_STEP);

    float3 b0 = FetchWorkRgb(base + int2(-1,  0) * SD_SFUMATO_STEP);
    float3 b1 = FetchWorkRgb(base + int2( 0,  0) * SD_SFUMATO_STEP);
    float3 b2 = FetchWorkRgb(base + int2( 1,  0) * SD_SFUMATO_STEP);
    float3 b3 = FetchWorkRgb(base + int2( 2,  0) * SD_SFUMATO_STEP);

    float3 c0 = FetchWorkRgb(base + int2(-1,  1) * SD_SFUMATO_STEP);
    float3 c1 = FetchWorkRgb(base + int2( 0,  1) * SD_SFUMATO_STEP);
    float3 c2 = FetchWorkRgb(base + int2( 1,  1) * SD_SFUMATO_STEP);
    float3 c3 = FetchWorkRgb(base + int2( 2,  1) * SD_SFUMATO_STEP);

    float3 tensorSum = EvalPixelStructure(a0, a1, a2, b0, b1, b2, c0, c1, c2)
                     + EvalPixelStructure(a1, a2, a3, b1, b2, b3, c1, c2, c3);

    float3 d0 = FetchWorkRgb(base + int2(-1,  2) * SD_SFUMATO_STEP);
    float3 d1 = FetchWorkRgb(base + int2( 0,  2) * SD_SFUMATO_STEP);
    float3 d2 = FetchWorkRgb(base + int2( 1,  2) * SD_SFUMATO_STEP);
    float3 d3 = FetchWorkRgb(base + int2( 2,  2) * SD_SFUMATO_STEP);

    tensorSum += EvalPixelStructure(b0, b1, b2, c0, c1, c2, d0, d1, d2)
               + EvalPixelStructure(b1, b2, b3, c1, c2, c3, d1, d2, d3);

    int tech = clamp(cTechnique, 0, 2);
    float depthW = 1.0;

    [branch]
    if (tech != 0)
    {
        int2 wlast = int2(SD_SFUMATO_WORK_W, SD_SFUMATO_WORK_H) - 1;
        float2 m = 0.0;

        [unroll]
        for (int dy = -1; dy <= 1; ++dy)
            m = max(m, tex2Dfetch(sSD_Sfumato_C, clamp(wpos + int2(0, dy), int2(0, 0), wlast)).xy);

        float dispStep = min(m.x, m.y);
        float thr = SanitizeFinite(cThreshold, 0.0, 1.0);
        // 0.038 floor rejects C0 surface creases even at minimum Threshold
        float thrD = lerp(0.038, 0.56, thr * thr);
        depthW = smoothstep(thrD, thrD * 1.35 + 0.03, dispStep);
    }

    return float4(tensorSum * 0.25, depthW);
}

// Four bilinear taps at 0.40 half-res px smooth stair-step orientation while keeping edges compact
// Depth weight takes the tap maximum so the silhouette gate covers the whole stroke footprint under temporal jitter
float4 PS_SD_Sfumato_Smooth(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float2 o = SD_SFUMATO_WORK_RCP * 0.40;
    float4 t00 = tex2Dlod(sSD_Sfumato_B, float4(texcoord + float2(-o.x, -o.y), 0.0, 0.0));
    float4 t10 = tex2Dlod(sSD_Sfumato_B, float4(texcoord + float2( o.x, -o.y), 0.0, 0.0));
    float4 t01 = tex2Dlod(sSD_Sfumato_B, float4(texcoord + float2(-o.x,  o.y), 0.0, 0.0));
    float4 t11 = tex2Dlod(sSD_Sfumato_B, float4(texcoord + float2( o.x,  o.y), 0.0, 0.0));

    float3 avg = (t00.xyz + t10.xyz + t01.xyz + t11.xyz) * 0.25;
    float depthW = max(max(t00.w, t10.w), max(t01.w, t11.w));
    float r2 = sqrt(avg.y * avg.y + avg.z * avg.z);
    float strength = 0.5 * (avg.x + r2);
    float coherence = saturate(r2 * rcp(max(avg.x, 0.0) + 1e-6));

    // Squared Threshold curve spreads control from fine texture and aliasing steps up to major contours only
    float thr = SanitizeFinite(cThreshold, 0.0, 1.0);
    float tE = lerp(0.012, 0.36, thr * thr);

    int tech = clamp(cTechnique, 0, 2);
    float depthGate = smoothstep(0.05, 0.45, depthW);
    float techW = (tech == 0) ? 1.0 : ((tech == 1) ? lerp(0.5, 1.0, depthGate) : depthGate);

    // 0.40 floor lets corners and isolated specks join neighboring strokes instead of standing out unblended
    float edgeMask = smoothstep(tE, tE * 2.0 + 0.02, strength) * (0.40 + 0.60 * smoothstep(0.10, 0.45, coherence)) * techW;

    // Encode unit double-angle scaled by coherence and edge strength so flat neighbors carry exact 0
    float wOrient = coherence * (strength * rcp(strength + 0.06));
    float orientScale = (r2 > 1e-6) ? (wOrient * rcp(max(r2, 1e-6))) : 0.0;
    return float4(avg.y * orientScale, avg.z * orientScale, edgeMask, 0.0);
}

float4 PS_SD_Sfumato(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2D(ReShade::BackBuffer, texcoord);
    float amt = SanitizeFinite(cAmount, 0.0, 1.0);

    [branch]
    if (amt <= 0.0)
        return src;

    float4 tens = tex2Dlod(sSD_Sfumato_C, float4(texcoord * SD_SFUMATO_UV_SCALE, 0.0, 0.0));
    float edgeMask = tens.z;

    [branch]
    if (edgeMask <= 0.0)
#if SD_SFUMATO_USE_PREPASS
        return float4(SanitizeFinite(src.rgb, -65504.0, 65504.0), src.a);
#else
        return src;
#endif

#if SD_SFUMATO_USE_PREPASS
    float3 uCenter = ToWorkSignal(src.rgb);
#else
    float3 uCenter = src.rgb;
#endif

    // Stroke length and cross offset scale with screen height so the look matches across resolutions
    float r = SanitizeFinite(cRadius, 0.0, 1.0);
    float scale = BUFFER_HEIGHT * (1.0 / 1440.0);
    float strokeLen = scale * (1.0 + 5.0 * r);
    int n = clamp((int)ceil(strokeLen), 2, 18);
    float2 rcpSize = float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
    float2 stepUv = (strokeLen / n) * rcpSize;
    float2 halfStepUv = 0.5 * stepUv;
    float2 crossUv = (scale * (0.20 + 0.40 * r)) * rcpSize;
    float kStep = -2.0 / (n * n);
    float2 t0 = AlignTangent(tens.xy, float2(0.0, 1.0));

    // Lockstep midpoint leapfrog LIC traces both half-strokes while stopping cleanly at flat boundaries
    float wCenter = 0.25 * (float)n;
    float3 sum = uCenter * wCenter;
    float wSum = wCenter;
    float2 dirPos = t0,  pPos = texcoord;
    float2 dirNeg = -t0, pNeg = texcoord;

    [loop]
    for (int i = 1; i <= n; ++i)
    {
        float4 cPos = tex2Dlod(sSD_Sfumato_C, float4((pPos + dirPos * halfStepUv) * SD_SFUMATO_UV_SCALE, 0.0, 0.0));
        float4 cNeg = tex2Dlod(sSD_Sfumato_C, float4((pNeg + dirNeg * halfStepUv) * SD_SFUMATO_UV_SCALE, 0.0, 0.0));
        dirPos = AlignTangent(cPos.xy, dirPos);
        dirNeg = AlignTangent(cNeg.xy, dirNeg);
        pPos += dirPos * stepUv;
        pNeg += dirNeg * stepUv;

        float wt = exp(kStep * (i * i));
        float wPos = wt * smoothstep(0.0, 0.15, cPos.z);
        float wNeg = wt * smoothstep(0.0, 0.15, cNeg.z);
        float side = ((i & 1) != 0) ? 1.0 : -1.0;
#if SD_SFUMATO_USE_PREPASS
        sum += tex2Dlod(sSD_Sfumato_A, float4(pPos + float2(-dirPos.y, dirPos.x) * (side * crossUv), 0.0, 0.0)).rgb * wPos
             + tex2Dlod(sSD_Sfumato_A, float4(pNeg + float2(-dirNeg.y, dirNeg.x) * (side * crossUv), 0.0, 0.0)).rgb * wNeg;
#else
        sum += tex2Dlod(ReShade::BackBuffer, float4(pPos + float2(-dirPos.y, dirPos.x) * (side * crossUv), 0.0, 0.0)).rgb * wPos
             + tex2Dlod(ReShade::BackBuffer, float4(pNeg + float2(-dirNeg.y, dirNeg.x) * (side * crossUv), 0.0, 0.0)).rgb * wNeg;
#endif
        wSum += wPos + wNeg;
    }
    float3 stroke = sum * rcp(wSum);

#if SD_SFUMATO_USE_PREPASS
    // Restrains HDR highlight streaks that would otherwise lift neighbors far above reference white
    float liftHdr   = max(Max3(stroke) - max(1.0, Max3(uCenter)), 0.0);
    float haloGuard = rcp(1.0 + 12.0 * liftHdr * liftHdr);

    // Concave Amount response makes the default clearly visible while 1.0 still reaches full strength
    float w = amt * (2.0 - amt) * edgeMask * haloGuard;
    return float4(FromWorkSignal(lerp(uCenter, stroke, w)), src.a);
#else
    // Concave Amount response makes the default clearly visible while 1.0 still reaches full strength
    float w = amt * (2.0 - amt) * edgeMask;
    return float4(lerp(uCenter, stroke, w), src.a);
#endif
}

technique SD_Sfumato <
    ui_label = "SD Sfumato";
    ui_tooltip = "Smooths harsh edges along contours for a softer, painterly look without blurring detail.";
>
{
    pass DepthRaw
    {
        VertexShader = VS_SD_Sfumato_Depth;
        PixelShader = PS_SD_Sfumato_DepthRaw;
        RenderTarget = SD_Sfumato_TexB;
    }
    pass DepthDilateH
    {
        VertexShader = VS_SD_Sfumato_Depth;
        PixelShader = PS_SD_Sfumato_DepthDilateH;
        RenderTarget = SD_Sfumato_TexC;
    }
#if SD_SFUMATO_USE_PREPASS
    pass Prepass
    {
        VertexShader = VS_SD_Sfumato_RT;
        PixelShader = PS_SD_Sfumato_Prepass;
        RenderTarget = SD_Sfumato_TexA;
    }
#endif
    pass Structure
    {
        VertexShader = VS_SD_Sfumato_RT;
        PixelShader = PS_SD_Sfumato_Structure;
        RenderTarget = SD_Sfumato_TexB;
    }
    pass Smooth
    {
        VertexShader = VS_SD_Sfumato_RT;
        PixelShader = PS_SD_Sfumato_Smooth;
        RenderTarget = SD_Sfumato_TexC;
    }
    pass Stroke
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Sfumato;
    }
}
