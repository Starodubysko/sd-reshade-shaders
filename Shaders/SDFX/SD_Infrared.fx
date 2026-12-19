// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Starodubysko (https://github.com/Starodubysko/sd-reshade-shaders)

#include "ReShade.fxh"

uniform int cFilter <
    ui_type = "combo";
    ui_items = "590 nm\0"
               "665 nm\0"
               "720 nm\0"
               "720 nm (B&W)\0"
               "850 nm (B&W)\0"
               "Aerochrome 1443\0"
               "IR Chrome\0";
    ui_label = "Filter";
    ui_tooltip = "590 nm, 665 nm and 720 nm render false color from golden foliage to frosty white against blue skies.\n"
                 "720 nm (B&W) and 850 nm (B&W) render high-contrast monochrome with bright foliage and dark skies.\n"
                 "Aerochrome 1443 shifts foliage to crimson, reds to gold and skies to cyan.\n"
                 "IR Chrome shifts foliage to crimson while keeping skies azure and skin natural.";
> = 5;

uniform float cAmount <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Amount";
    ui_tooltip = "Sets infrared filter strength.";
> = 1.00;

uniform float cColorShift <
    ui_type = "slider";
    ui_min = -1.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Color Shift";
    ui_tooltip = "Shifts warm hues across gold, coral, pink and scarlet in color filters.\nAdds subtle warm or cool split toning in B&W filters.";
> = 0.00;

uniform float cFoliageBoost <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Foliage Boost";
    ui_tooltip = "Brightens green tones to approximate infrared foliage reflectance.\nCtrl+Click to enter values greater than 1.";
> = 0.70;

uniform float cDarkenBlues <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_label = "Darken Blues";
    ui_tooltip = "Darkens blue and cyan tones, especially clear skies and water.\nCtrl+Click to enter values greater than 1.";
> = 0.65;

uniform float cPreserveLuma <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Preserve Luma";
    ui_tooltip = "0 lets brightness shift with the filter.\n1 restores darkened tones while keeping infrared foliage bright.";
> = 0.00;

uniform float cSkinGlow <
    ui_type = "slider";
    ui_min = 0.00;
    ui_max = 1.00;
    ui_step = 0.05;
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Skin Glow";
    ui_tooltip = "Brightens and gently softens skin tones for an infrared portrait glow.\nKeep at 0 for scenes without characters.";
> = 0.00;

uniform bool cDepthAssist <
    ui_category = "Advanced";
    ui_category_closed = true;
    ui_label = "Depth Assist";
    ui_tooltip = "Uses the depth buffer to ramp blue darkening from foreground to far skies and cut distant haze.\nRequires the Generic Depth add-on. Use DisplayDepth.fx to verify depth alignment.";
> = false;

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

sampler sSD_Infrared_Depth { Texture = ReShade::DepthBufferTex; AddressU = CLAMP; AddressV = CLAMP; MagFilter = POINT; MinFilter = POINT; MipFilter = POINT; };

// IEEE range check scrubs NaN to 0 across D3D, OpenGL and Vulkan
float SanitizeFinite(float x, float lo, float hi) { return (x >= lo) ? ((x <= hi) ? x : hi) : ((x < lo) ? lo : 0.0); }

float3 SanitizeFinite(float3 x, float lo, float hi) { return float3(SanitizeFinite(x.r, lo, hi), SanitizeFinite(x.g, lo, hi), SanitizeFinite(x.b, lo, hi)); }

float Max3(float3 c) { return max(c.r, max(c.g, c.b)); }
float Min3(float3 c) { return min(c.r, min(c.g, c.b)); }

float SoftPos(float x, float k) { return 0.5 * (x + sqrt(x * x + k)); }

// Smooth C2 algebraic knee bounded strictly below knee plus span
float C2Knee(float x, float knee, float span)
{
    float over = max(x - knee, 0.0);
    float t = min(over * rcp(max(span, 1e-30)), 1e8);
    return (over > 0.0) ? (knee + span * (t * rsqrt(1.0 + t * t))) : x;
}

// Guard 0 avoids log2(0) NaN while keeping zero inputs exact
float SafePow(float x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : 0.0; }
float3 SafePow(float3 x, float e) { return x > 0.0 ? pow(max(x, 1e-30), e) : float3(0.0, 0.0, 0.0); }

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

float LinearToSrgb(float l)
{
    float a = abs(l);
    return (l >= 0.0 ? 1.0 : -1.0) * (a <= 0.003039935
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
    float depth = tex2Dlod(sSD_Infrared_Depth, float4(tc, 0.0, 0.0)).x * RESHADE_DEPTH_MULTIPLIER;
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

// Smooth LMS and linear-RGB positivity-cone knees avoid hard clipping Mach bands
float3 OklabToLinearSmooth(float3 lab, float3 origRgb)
{
    float3 res = origRgb;
    float L = lab.x;
    float C = sqrt(dot(lab.yz, lab.yz));
    if (L > 1e-7 && C > 1e-7)
    {
        float invC = rcp(max(C, 1e-7));
        float cosH = lab.y * invC;
        float sinH = lab.z * invC;
        float3 kVec = float3(0.3963377922, -0.1055613423, -0.0894841821) * cosH
                    + float3(0.2158037581, -0.0638541748, -1.2914855379) * sinH;
        float uKs = -kVec.z - (2.0 / 3.0);
        float sLmsMax = rcp((2.0 / 3.0) + 0.5 * (uKs + sqrt(uKs * uKs + 0.02)));
        float sSafe = C2Knee(C * rcp(max(L, 1e-7)), 0.84 * sLmsMax, 0.155 * sLmsMax);
        float3 rgb = LmsCbrtToLinear(L + (L * sSafe) * kVec);

        float yOut = max(WorkLuma(rgb), L * L * L * 0.15);
        float rOut = max(1.0 - Min3(rgb) * rcp(max(yOut, 1e-30)), 0.0);
        if (rOut > 0.84)
            rgb = max(yOut + (rgb - yOut) * (C2Knee(rOut, 0.84, 0.155) * rcp(max(rOut, 0.84))), 0.0);
        res = max(rgb, 0.0);
    }
    return res;
}

float2 ApplyWarmGateShift(float2 ab, float angleRad, float2 gateDir)
{
    float C = sqrt(dot(ab, ab));
    float w = SoftPos(dot(ab, gateDir), 2e-4) * rcp(C + 0.015);
    float sn, cs;
    sincos(angleRad * w, sn, cs);
    return float2(ab.x * cs - ab.y * sn, ab.x * sn + ab.y * cs);
}

// First and second angular derivatives of the Von Mises dye potential pull scattered off-axis hues toward film poles
void EvalDyeCohesion(float2 u, bool isAero, out float u1, out float u2)
{
    [branch]
    if (isAero)
    {
        // Poles at 10, 78 and 225 deg
        const float3 cosP = float3(0.98480775, 0.20791169, -0.70710678);
        const float3 sinP = float3(0.17364818, 0.97814760, -0.70710678);
        float3 cs = u.x * cosP + u.y * sinP;
        float3 sn = u.y * cosP - u.x * sinP;
        float kap = 2.6;
        float3 z = kap * cs;
        float3 e = exp(z - Max3(z));
        float3 p = e * rcp(e.x + e.y + e.z);
        u1 = -dot(p, sn);
        u2 = -dot(p, cs) + kap * max(dot(p, sn * sn) - u1 * u1, 0.0);
    }
    else
    {
        // Bipolar poles at 34 and 214 deg (|kc| is at most 1.6 so exp(2*kc) stays well within FP32 range)
        float cs = dot(u, float2(0.82903757, 0.55919290));
        float sn = u.y * 0.82903757 - u.x * 0.55919290;
        float e2 = exp(3.2 * cs);
        float th = (e2 - 1.0) * rcp(e2 + 1.0);
        u1 = -th * sn;
        u2 = -th * cs + 1.6 * (1.0 - th * th) * sn * sn;
    }
}

float OklabL(float3 c)
{
#if SD_IS_HDR
    float3 lms = float3(
        dot(c, float3(0.6167557708, 0.3601984168, 0.0230458124)),
        dot(c, float3(0.2651330423, 0.6358393741, 0.0990275836)),
        dot(c, float3(0.1001026038, 0.2039065224, 0.6959908738)));
#else
    float3 lms = float3(
        dot(c, float3(0.4122214708, 0.5363325363, 0.0514459929)),
        dot(c, float3(0.2119034982, 0.6806995452, 0.1073969566)),
        dot(c, float3(0.0883024619, 0.2817188376, 0.6299787005)));
#endif
    float3 lmsC = SafePow(lms, 1.0 / 3.0);
    return dot(lmsC, float3(0.2104542553, 0.7936177850, -0.0040720403));
}

// Asymmetric Oklab L scaling restores darkened tones while keeping infrared foliage bright
float3 ApplyPreserveLuma(float3 posIn, float3 outRgb, float pLuma)
{
    float lIn = 0.0;
    float lOut = 0.0;
    [loop]
    for (int li = 0; li < 2; ++li)
    {
        float lVal = OklabL((li == 0) ? posIn : outRgb);
        if (li == 0)
            lIn = lVal;
        else
            lOut = lVal;
    }
    float d = lIn - lOut;
    // Scale-invariant shifted SoftPos stays smooth, zero at d = 0 and strictly monotonic in lOut
    float s = 0.031622777 * lIn;
    float g = 0.5 * (d + sqrt(d * d + s * s)) - 0.5 * s;
    float lNew = max(lOut + pLuma * (0.30 * d + 0.70 * g), 0.0);

    // Uniform Oklab (L, a, b) scaling by r equals linear RGB * r^3 with exact hue and neutral invariance
    float r = lNew * rcp(max(lOut, 1e-5));
    float gain = C2Knee(r * r * r, 16.0, 48.0);
    float3 rgb = outRgb * gain;

#if SD_IS_HDR
    float mRef = max(1.0, max(Max3(posIn), Max3(outRgb)));
    float invM = rcp(mRef);
    float3 uA = posIn * invM;
    float3 uB = outRgb * invM;
    float3 uA2 = uA * uA;
    float3 uB2 = uB * uB;
    float3 uA4 = uA2 * uA2;
    float3 uB4 = uB2 * uB2;
    float sRef = invM * invM;
    float sRef2 = sRef * sRef;
    float ceilRef = mRef * sqrt(sqrt(sqrt(sRef2 * sRef2 + dot(uA4, uA4) + dot(uB4, uB4))));
#else
    float3 exA = max(posIn - 1.0, 0.0);
    float3 exB = max(outRgb - 1.0, 0.0);
    float e2 = dot(exA, exA) + dot(exB, exB);
    float ceilRef = 1.0 + e2 * rcp(sqrt(e2 + 0.01) + 0.1);
#endif
    float maxRgb = Max3(rgb);
    float yCur = WorkLuma(rgb);
    if (ceilRef > yCur + 1e-6)
    {
        float rHi = max(maxRgb - yCur, 0.0) * rcp(max(ceilRef - yCur, 1e-6));
        if (rHi > 0.84)
            rgb = max(yCur + (rgb - yCur) * (C2Knee(rHi, 0.84, 0.155) * rcp(max(rHi, 0.84))), 0.0);
    }
    return rgb;
}

// Orthonormal 2D opponent cues (134 deg asymmetric foliage, -102 deg blue sky and dark water)
void EvalSpectralCues(float3 c, out float S, out float rc2, out float ux, out float uy, out float wFol, out float wBlue, out float wWat)
{
    S = c.r + c.g + c.b;
#if SD_IS_HDR
    float3 c709 = Bt2020ToBt709(c);
    float s709 = max(c709.r + c709.g + c709.b, 0.0);
#else
    float3 c709 = c;
    float s709 = S;
#endif
    float wLit = (s709 * s709) * rcp(s709 * s709 + 1e-6);
    float3 rgb = c709 * rcp(s709 + 1e-6);
    float xc = (rgb.r - rgb.g) * 0.70710678;
    float yc = (rgb.r + rgb.g - 2.0 * rgb.b) * 0.40824829;
    rc2 = xc * xc + yc * yc;
    float invRc = rsqrt(rc2 + 1e-8);
    ux = xc * invRc;
    uy = yc * invRc;
    float Y = WorkLuma(c);

    // Asymmetric foliage lobe keeps warm side narrow while easing cyan-green bokeh transitions
    float cFol = -0.6946584 * ux + 0.7193398 * uy;
    float sFol = -0.7193398 * ux - 0.6946584 * uy;
    float cyanSide = 0.5 * (1.0 + sFol * rsqrt(sFol * sFol + 0.04));
    float kFol = lerp(6.0, 3.2, cyanSide);
#if SD_IS_HDR
    float hiFol = rcp(1.0 + 0.02 * Y * Y);
#else
    float hiFol = rcp(1.0 + 0.20 * Y * Y);
#endif
    wFol = wLit * (rc2 * rcp(rc2 + 0.009)) * exp(kFol * (cFol - 1.0)) * hiFol;

    float cSky = -0.2079117 * ux - 0.9781476 * uy;
    wBlue = wLit * (rc2 * rcp(rc2 + 0.010)) * exp(4.6 * (cSky - 1.0));
    wWat = wBlue * (1.0 - smoothstep(0.05, 0.40, Y)) * 0.55;
}

float EvalNirScalar(float3 c, float S, float wFol, float wRayEff, float wWatEff, float woodAmt, float skyAmt, float skyScale)
{
    // Longpass continuum keeps neutral grays exact while lifting warm pigments past visible red
#if SD_IS_HDR
    float N_base = dot(c, float3(0.75, 0.22, 0.03));
#else
    float N_base = dot(c, float3(0.80, 0.18, 0.02));
#endif
    float dR = c.r - 0.5 * (c.g + c.b);
    float redCont = (dR > 0.0) ? (0.32 * dR * dR * dR * rcp(dR * dR + 0.015 * S * S + 1e-12)) : 0.0;
    float N0 = N_base + redCont;

    float folBase = 0.75 * c.g + 0.25 * c.r;
    float rawBoost = 5.4 * woodAmt * wFol * folBase;
    float woodScale = max(1.0, folBase);
    float woodLift = rawBoost * rcp(1.0 + 0.80 * rawBoost * rcp(woodScale));
    float atten = exp(-2.4 * skyAmt * skyScale * wRayEff - 1.7 * skyAmt * wWatEff);
    return (N0 + woodLift) * atten;
}

// Recover linear-optics mixture across AA leaf-to-sky edges in sqrt space without blooming HDR clouds
float EvalEdgePairSqN(float3 sqP, float sqN, float3 sA, float3 sB, float woodAmt, float skyAmt, float skyScale)
{
    float outSqN = sqN;
    float3 d = sB - sA;
    float d2 = dot(d, d);
    float scale2 = 0.02 + 0.04 * (dot(sA, sA) + dot(sB, sB));
    float contrastW = d2 * rcp(d2 + scale2);
    float t = saturate(dot(sqP - sA, d) * rcp(d2 + 1e-8));
    float midW = smoothstep(0.0, 0.15, min(t, 1.0 - t));
    float3 diff = sqP - (sA + t * d);
    float collinW = exp(-dot(diff, diff) * rcp(0.04 * d2 + 1e-5));
    float geomW = saturate(woodAmt * 4.0) * contrastW * midW * collinW;
    [branch]
    if (geomW > 0.005)
    {
        float maxWf = 0.0;
        float sqMix = 0.0;
        [loop]
        for (int side = 0; side < 2; ++side)
        {
            float3 sSide = (side == 0) ? sA : sB;
            float3 pSide = sSide * sSide;
            float sSum, rc2S, uxS, uyS, wfS, wbS, wwS;
            EvalSpectralCues(pSide, sSum, rc2S, uxS, uyS, wfS, wbS, wwS);
            maxWf = max(maxWf, wfS);
            float nS = EvalNirScalar(pSide, sSum, wfS, wbS, wwS, woodAmt, skyAmt, skyScale);
            sqMix += ((side == 0) ? (1.0 - t) : t) * sqrt(max(nS, 0.0));
        }
        float folGate = saturate((maxWf - 0.15) * (1.0 / 0.35));
        outSqN = sqN + (geomW * folGate) * max(sqMix - sqN, 0.0);
    }
    return outSqN;
}

float4 PS_SD_Infrared(float4 vpos : SV_Position, float2 texcoord : TEXCOORD) : SV_Target
{
    float4 src = tex2Dlod(ReShade::BackBuffer, float4(texcoord, 0.0, 0.0));
    float amt = SanitizeFinite(cAmount, 0.0, 1.0);

    [branch]
    if (amt <= 0.0)
        return src;

    float3 lin = ToLinearWork(SanitizeFinite(src.rgb, -65504.0, 65504.0));
    float3 posIn = max(lin, 0.0);
    float3 neg = min(lin, 0.0);

    float3 u4 = SanitizeFinite(float3(cFoliageBoost, cDarkenBlues, 0.0), 0.0, 4.0);
    float woodAmt = u4.x;
    float skyAmt = u4.y;
    float skinAmt = SanitizeFinite(cSkinGlow, 0.0, 1.0);
    int filterIdx = clamp(cFilter, 0, 6);

    float Y = WorkLuma(posIn);
    // Rayleigh atmospheric scattering weakens steeply from 590 nm to 850 nm
    float skyScale = (filterIdx == 0 || filterIdx >= 5) ? 0.42 : ((filterIdx == 1) ? 0.62 : ((filterIdx <= 3) ? 0.85 : 1.00));

    float3 posWork = posIn;
    float mFar = 0.0;
#if !__RESHADE_PERFORMANCE_MODE__
    [branch]
#endif
    if (cDepthAssist)
    {
        float z = FetchLinearizedDepth(texcoord);
        // Smooth near-to-far ramp protects foreground blues while keeping finite-depth sky domes at full darkening
        mFar = smoothstep(0.20, 0.65, z);
        float mDist = smoothstep(0.06, 0.70, z) * (1.0 - smoothstep(0.975, 0.995, z));
        [branch]
        if (mDist > 0.0)
        {
            float S0 = posWork.r + posWork.g + posWork.b;
            float invS0 = rcp(S0 + 1e-6);
            float rc2_0 = max(dot(posWork, posWork) - (1.0 / 3.0) * S0 * S0, 0.0) * (invS0 * invS0);
            float hiKeep = rcp(1.0 + 0.35 * Y * Y);
            float hazeGain = mDist * hiKeep * (0.35 + 0.65 * min(skyAmt, 1.5));

            // Rayleigh airlight removal strips distant cool veil before cues and color filters
            float3 ex3 = max(float3(posWork.b - posWork.r, posWork.g - posWork.r, posWork.b - 0.85 * posWork.g), 0.0);
            ex3 = (ex3 * ex3) * rsqrt(ex3 * ex3 + 1.6e-5);
            float blueDom = ex3.z * rcp(ex3.x + 0.02);
            float rayMask = hazeGain * (blueDom * rcp(blueDom + 0.25));
            posWork.gb = max(posWork.gb - rayMask * float2(0.20 * ex3.y, 0.52 * ex3.x), 0.0);

            // Color-neutral Mie veil contrast cut deepens washed-out distant mist without crushing pure black
            float mieMask = hazeGain * rcp(1.0 + 6.0 * rc2_0);
            posWork *= (1.0 - 0.36 * mieMask);
        }
    }

    float sWork, rc2, ux, uy, wFol, wBlue, wWat;
    EvalSpectralCues(posWork, sWork, rc2, ux, uy, wFol, wBlue, wWat);

    float wSkin = 0.0;
    [branch]
    if (skinAmt > 0.0)
    {
        float wLitW = (sWork * sWork) * rcp(sWork * sWork + 1e-6);
        float cSkn = 0.7193398 * ux + 0.6946584 * uy;
        float hiChroma = SoftPos(sqrt(rc2) - 0.34, 0.002);
        wSkin = wLitW * (rc2 * rcp(rc2 + 0.006)) * exp(10.0 * (cSkn - 1.0) - 16.0 * hiChroma * hiChroma);
    }

    float wRayEff = cDepthAssist ? (wBlue * lerp(0.25, 1.0, mFar)) : wBlue;
    float wWatEff = cDepthAssist ? (wWat * lerp(0.45, 1.0, mFar)) : wWat;

    // Gated local pass preserves leaf micro-contrast, softens skin and prevents dark AA edge halos
    float detailMul = 1.0;
    bool doDetail = (wFol * woodAmt > 0.06);
    bool doSkin = (skinAmt * wSkin > 0.03);
    float2 px = float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
    [branch]
    if (doDetail || doSkin)
    {
        float2 localPx = px * max(BUFFER_HEIGHT * (1.0 / 1080.0), 1.0);
        float invVar = rcp(0.04 * (Y * Y + 0.01));
        float wSum = 1.0;
        float3 baseAcc = posIn;
        [loop]
        for (int k = 0; k < 4; ++k)
        {
            float2 off = (k < 2)
                ? float2((k == 0) ? localPx.x : -localPx.x, 0.0)
                : float2(0.0, (k == 2) ? localPx.y : -localPx.y);
            float3 nk = max(ToLinearWork(SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(texcoord + off, 0.0, 0.0)).rgb, -65504.0, 65504.0)), 0.0);
            float3 dk = nk - posIn;
            float wk = exp(-dot(dk, dk) * invVar);
            wSum += wk;
            baseAcc += nk * wk;
        }
        float3 baseLin = baseAcc * rcp(wSum);
        if (doDetail)
        {
            float detail = clamp(posIn.g * rcp(max(baseLin.g, 1e-4)), 0.75, 1.30);
            detailMul = lerp(1.0, detail, 0.35 * wFol * saturate(woodAmt));
        }
        if (doSkin)
        {
            posWork = max(posWork + (baseLin - posIn) * (0.35 * skinAmt * wSkin), 0.0);
            sWork = posWork.r + posWork.g + posWork.b;
        }
    }

    float skinGain = (filterIdx < 5) ? (1.0 + 0.45 * skinAmt * wSkin) : 1.0;
    float N = EvalNirScalar(posWork, sWork, wFol, wRayEff, wWatEff, woodAmt, skyAmt, skyScale) * skinGain * detailMul;

    [branch]
    if (woodAmt > 0.0)
    {
        float sqN = sqrt(max(N, 0.0));
        float bestSqN = sqN;
        int maxPair = (rc2 > 0.003) ? 4 : 2;
        bool anyEdge = false;
        [loop]
        for (int pair = 0; pair < maxPair; ++pair)
        {
            if (pair == 2 && !anyEdge)
                break;
            float stepMul = (pair >= 2) ? 2.0 : 1.0;
            float2 off = ((pair & 1) == 0) ? float2(stepMul * px.x, 0.0) : float2(0.0, stepMul * px.y);
            bool pairActive;
            {
                float3 rA = tex2Dlod(ReShade::BackBuffer, float4(texcoord + off, 0.0, 0.0)).rgb;
                float3 rB = tex2Dlod(ReShade::BackBuffer, float4(texcoord - off, 0.0, 0.0)).rgb;
                float3 dr = rB - rA;
#if BUFFER_COLOR_SPACE == 2
                bool pairHasGreen = (wFol > 0.04) || (rA.g > 0.70 * max(rA.r, rA.b)) || (rB.g > 0.70 * max(rB.r, rB.b));
                pairActive = pairHasGreen && (dot(dr, dr) > 1e-9);
#else
                bool pairHasGreen = (wFol > 0.04) || (rA.g > 0.85 * max(rA.r, rA.b)) || (rB.g > 0.85 * max(rB.r, rB.b));
                pairActive = pairHasGreen && (dot(dr, dr) > 1e-7);
#endif
            }
            if (pairActive)
            {
                anyEdge = true;
                float3 sA = float3(0.0, 0.0, 0.0);
                float3 sB = float3(0.0, 0.0, 0.0);
                [loop]
                for (int side = 0; side < 2; ++side)
                {
                    float2 sOff = (side == 0) ? off : -off;
                    float3 sSide = sqrt(max(ToLinearWork(SanitizeFinite(tex2Dlod(ReShade::BackBuffer, float4(texcoord + sOff, 0.0, 0.0)).rgb, -65504.0, 65504.0)), 0.0));
                    if (side == 0)
                        sA = sSide;
                    else
                        sB = sSide;
                }
                bestSqN = max(bestSqN, EvalEdgePairSqN(sqrt(posIn), sqN, sA, sB, woodAmt, skyAmt, skyScale));
            }
        }
        N = bestSqN * bestSqN;
    }

    float3 outRgb = posWork;

    [branch]
    if (filterIdx <= 2)
    {
        // Rank-2 Bayer CFA longpass (590, 665, 720 nm): visible orange-red vs NIR + R-B swap
        float skyVis = dot(posWork, float3(0.45, 0.15, 0.40));
        float cSkyVis = (filterIdx == 0) ? 0.88 : ((filterIdx == 1) ? 0.72 : 0.55);
        float V_vis = lerp(posWork.r, skyVis, cSkyVis * wRayEff);
        float3 aMix = (filterIdx == 0)
            ? float3(0.02, 0.38, 0.76)
            : ((filterIdx == 1) ? float3(0.01, 0.20, 0.44) : float3(0.005, 0.09, 0.22));
        outRgb = lerp(N, V_vis, aMix);
    }
    else [branch] if (filterIdx <= 4)
    {
        // B&W infrared: 720 nm retains slight red luminance; 850 nm converges fully to NIR
        float mono = (filterIdx == 3) ? (0.15 * posWork.r + 0.85 * N) : N;
        outRgb = float3(mono, mono, mono);
    }
    else
    {
        // Aerochrome 1443 (5) and IR Chrome (6): false-color reversal / dual-bandpass with steep NIR red contrast
        bool isAero = (filterIdx == 5);
        float rOut = 0.94 * N + 0.06 * posWork.r;
        float gOut = isAero
            ? (0.86 * posWork.r + 0.10 * posWork.g + 0.04 * N)
            : (0.36 * posWork.g + 0.28 * posWork.b + 0.24 * posWork.r + 0.12 * N);
        float bOut = isAero
            ? (0.68 * posWork.g + 0.24 * posWork.b + 0.08 * N)
            : (0.74 * posWork.b + 0.14 * posWork.g + 0.12 * N);
        float eMid = (rOut + gOut + bOut) * (1.0 / 3.0);
        rOut = (eMid > 0.0) ? (eMid * SafePow(rOut * rcp(max(eMid, 1e-30)), isAero ? 1.35 : 1.30)) : 0.0;
        outRgb = float3(rOut, gOut, bOut);
    }

    float shift = SanitizeFinite(cColorShift, -1.0, 1.0);
    bool isBw = (filterIdx == 3 || filterIdx == 4);
    float outMax = Max3(outRgb);
    bool runOklab = isBw ? (abs(shift) > 1e-5) : (outMax - Min3(outRgb) > max(1e-7, 1e-5 * outMax));

    [branch]
    if (runOklab)
    {
        float3 lab = LinearToOklab(outRgb);
        [branch]
        if (isBw)
        {
            float t = saturate(LinearToSrgb(outRgb.r));
            float wHi = 4.0 * t * t * (1.0 - t);
            float wSh = 4.0 * t * (1.0 - t) * (1.0 - t);
            lab.yz = (float2(0.014, 0.028) * wHi + float2(-0.008, -0.018) * wSh) * shift;
        }
        else
        {
            float hiOver = max(lab.x - 0.72, 0.0);
            float hiTame = rcp(1.0 + 0.35 * hiOver * hiOver);
            float shiftAng = 0.0;
            float2 gateDir = float2(0.34, 0.94);
            bool doWarmShift = (abs(shift) > 1e-5);
            [branch]
            if (filterIdx <= 2)
            {
                float satScale = (filterIdx == 0) ? 1.42 : ((filterIdx == 1) ? 1.30 : 1.18);
                lab.yz *= satScale * hiTame;
                shiftAng = -shift * (0.58 + 0.30 * (shift * rsqrt(shift * shift + 0.25)));
            }
            else
            {
                float C = sqrt(dot(lab.yz, lab.yz));
                if (lab.x > 1e-7 && C > 1e-7)
                {
                    bool isAero = (filterIdx == 5);
                    float2 uH = lab.yz * rcp(C);
                    float u1, u2;
                    EvalDyeCohesion(uH, isAero, u1, u2);

                    float dh = (isAero ? 0.25 : 0.28) * u1;
                    float u2Pos = max(u2, 0.0);
                    float u2Sq = u2Pos * u2Pos;
                    float kC = rcp(1.0 + (isAero ? 0.35 : 0.38) * u2Sq * rcp(u2Sq + 1.2));
                    float C1 = C * kC * (isAero ? 1.16 : 1.18) * hiTame;

                    float S_ok = C * rcp(max(lab.x, 1e-6));
                    lab.x *= 1.0 - 0.08 * (1.0 - kC) * (S_ok * rcp(S_ok + 0.12));
                    float skW = skinAmt * wSkin;
                    lab.x *= 1.0 + 0.12 * skW;
                    C1 *= 1.0 - 0.15 * skW;

                    float sD, cD;
                    sincos(dh, sD, cD);
                    lab.yz = float2(uH.x * cD - uH.y * sD, uH.x * sD + uH.y * cD) * C1;
                    shiftAng = (isAero ? 0.55 : 0.48) * shift;
                    gateDir = isAero ? float2(1.0, 0.0) : float2(0.83, 0.56);
                }
                else
                {
                    doWarmShift = false;
                }
            }
            [branch]
            if (doWarmShift)
                lab.yz = ApplyWarmGateShift(lab.yz, shiftAng, gateDir);
        }
        outRgb = OklabToLinearSmooth(lab, outRgb);
    }

    float pLuma = SanitizeFinite(cPreserveLuma, 0.0, 1.0);
    [branch]
    if (pLuma > 0.0)
        outRgb = ApplyPreserveLuma(posIn, outRgb, pLuma);

    float3 finalPos = lerp(posIn, outRgb, amt);
#if !SD_IS_HDR
    float3 exIn = max(posIn - 1.0, 0.0);
    float e2In = dot(exIn, exIn);
    float ceilSdr = 1.0 + e2In * rcp(sqrt(e2In + 0.01) + 0.1);
    float3 dPos = finalPos - posIn;
    float act = dot(dPos, dPos);
    float peakSpan = 0.16 * ceilSdr * (act * rcp(act + 1e-4));
    float peakKnee = ceilSdr - peakSpan;
    float finalMax = Max3(finalPos);
    if (finalMax > peakKnee)
        finalPos *= C2Knee(finalMax, peakKnee, peakSpan) * rcp(max(finalMax, 1e-30));
#endif
    float outY = WorkLuma(finalPos);
    float negGain = min((outY + 1e-6) * rcp(Y + 1e-6), 4.0);
    float3 finalNeg = neg * lerp(1.0, negGain, amt);

    return float4(FromLinearWork(finalPos + finalNeg), src.a);
}

technique SD_Infrared <
    ui_label = "SD Infrared";
    ui_tooltip = "Approximates false-color and monochrome infrared filters while keeping neutral tones unchanged.";
>
{
    pass
    {
        VertexShader = PostProcessVS;
        PixelShader = PS_SD_Infrared;
    }
}
