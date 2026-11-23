### ReShade shaders I missed having or was curious enough to make ✨

[![ReShade](https://img.shields.io/badge/ReShade-5.2+-E76F51.svg)](https://reshade.me)
[![Compatibility](https://img.shields.io/badge/Compatibility-SDR%20%26%20HDR-2EA043.svg)](#hdr-notes)
[![License](https://img.shields.io/badge/License-MPL%202.0-0969DA.svg)](LICENSE)

> [!NOTE]
> Developed with LLM assistance and verified mathematically in HDR,
> since I don't have a compatible monitor. If you spot any quirks across different
> setups, have suggestions or feedback, feel free to open an
> [issue](https://github.com/Starodubysko/sd-reshade-shaders/issues) or
> [pull request](https://github.com/Starodubysko/sd-reshade-shaders/pulls) =)

[Installation](#installation) · [Shaders](#shaders) · [Load Order](#load-order) · [HDR Notes](#hdr-notes) · [Support](#support)

## Installation

Requires ReShade 5.2+ for automatic HDR color space detection; earlier versions default to SDR.

### RHI

[**RHI**](https://theultraplace.com/tools/rhi/) bundles this pack alongside dozens of other curated shader packs and keeps it updated automatically:

1. Open **Shaders & Addons → Global Shaders** and enable **SD Shaders by Starodubysko** under **Extra**.
2. By default, RHI checks downloaded packs on every launch, pulls repository updates and syncs changed files into managed game folders.

### Manual

1. Clone or [download](https://github.com/Starodubysko/sd-reshade-shaders/archive/refs/heads/main.zip) this repository.
2. Copy `Shaders/SDFX` or individual `.fx` files into `reshade-shaders/Shaders`
   in your ReShade installation, usually inside the game folder.

In the game, open the ReShade overlay (Home tab), enable the shaders and arrange them using the [load order](#load-order). Reload the effects if the game was already running.

## Shaders

### `SD_Umbra`

> Deepens shadows and lowers washed-out black levels while keeping midtones and highlights unchanged.

<table><tr><td width="560">

https://github.com/user-attachments/assets/ae2ffb47-6025-473f-96a3-54f65bbbc4ad

</td></tr></table>

<details>
<summary>Details</summary>

Darkens shadows smoothly while keeping near-black detail visible unless Black Point is raised. Saturated colors are judged by their brightest channel so vivid hues are not treated as shadows, while midtones and highlights stay untouched.

**Techniques**

- **Luma** (default) darkens RGB uniformly to keep hue and saturation.
- **RGB** darkens each channel separately to increase saturation in shadows.

**Controls**

- **Amount** sets shadow darkening strength.
- **Range** sets how far the effect extends from deep shadows toward midtones.
- **Black Point** lowers washed-out black levels to zero; high values clip near-black detail.

</details>

### `SD_Contrast`

> Increases or decreases midtone contrast without lifting pure black.

<table><tr><td width="560">

https://github.com/user-attachments/assets/4313f838-ca65-4a36-b084-43aefdabbbb2

</td></tr></table>

<details>
<summary>Details</summary>

Expands or compresses tonal contrast around the pivot. Pure black, the pivot and reference white stay unchanged, while highlights above reference white transition smoothly without clipping.

**Controls**

- **Amount** increases contrast above 0 and softens it below 0.
- **Pivot** sets the balance point between shadows and highlights; higher values darken midtones when increasing contrast and brighten them when softening.
- **Channel Mix** keeps original saturation at 0 and scales RGB channels separately at 1, linking saturation to contrast.

</details>

### `SD_Polarizer`

> Darkens and saturates washed-out colors while keeping hues and neutral tones unchanged.

<table><tr><td width="560">

https://github.com/user-attachments/assets/b603d873-8e20-4db8-b714-094cd26db794

</td></tr></table>

<details>
<summary>Details</summary>

Cuts surface glare and deepens hazy, washed-out colors without shifting hues. Neutral tones and fully saturated colors stay unchanged, while deep shadows and red-dominant hues respond more gently.

**Controls**

- **Amount** sets polarization strength.
- **Shadow Rolloff** reduces the effect in shadows.

</details>

### `SD_SubSat`

> Darkens or softens saturated colors while keeping neutral tones unchanged.

<table><tr><td width="560">

https://github.com/user-attachments/assets/0aaaa298-2479-450a-9ccf-935b5f5a6a7d

</td></tr></table>

<details>
<summary>Details</summary>

Adjusts saturated colors by density and brightness rather than pushing RGB channels apart. Neutral tones stay unchanged across the entire tonal range.

**Controls**

- **Amount** darkens saturated colors above 0; lightens and desaturates them below 0.
- **Separation** adjusts RGB channels uniformly at 0 and widens channel differences at 1 for deeper color or softer pastels.
- **Range** sets how far the effect extends from dark toward bright colors.
- **Highlight Rolloff** reduces the effect on bright peaks and HDR highlights.

</details>

### `SD_BleachBypass`

> Increases contrast, deepens shadows and mutes color for a bleach-bypass film look.

<table><tr><td width="560">

https://github.com/user-attachments/assets/a957ff8c-a365-438a-b7fa-dc7be39bb770

</td></tr></table>

<details>
<summary>Details</summary>

Models silver-retention film processing for stronger tonal contrast and muted color. Pure black stays exact, neutral reference white stays unchanged and highlights roll off smoothly.

**Techniques**

- **Subtle** (default) protects amber and skin tones, mutes green and cyan hues and gently deepens shadows.
- **Balanced** deepens shadows and lower midtones with uniform desaturation and color darkening.
- **Intense** combines deep shadows, lifted upper midtones and strong desaturation.
- **Color** skips neutral contrast and applies only desaturation, color darkening and Tone.

**Controls**

- **Amount** sets contrast and desaturation strength.
- **Tone** leaves colors untinted at Neutral (default) or tints shadows and midtones with Cool (steel blue), Warm (amber) or Emerald (cyan-green) while keeping pure black and reference white neutral.
- **Tone Amount** sets tint strength independently of Amount.

</details>

### `SD_Orton`

> Blends the image with an overexposed out-of-focus copy for a soft glow and deep shadows.

<table><tr><td width="560">

https://github.com/user-attachments/assets/4ff85882-a032-497e-80b5-46c0029ec8b6

</td></tr></table>

<details>
<summary>Details</summary>

Bright areas bloom softly into their surroundings while broad shadows deepen and colors gain density. Flat areas at or above reference white stay unchanged, while small isolated highlights dim slightly against dark backgrounds.

**Techniques**

- **Classic** (default) overexposes the sharp image, softening fine detail into the glow.
- **Sharp** overexposes only the blurred copy to keep fine detail crisp.

**Controls**

- **Amount** sets glow and contrast strength.
- **Radius** sets the glow spread relative to screen height.

</details>

### `SD_Sfumato`

> Smooths harsh edges along contours for a softer, painterly look without blurring detail.

<table><tr><td width="560">

https://github.com/user-attachments/assets/b80f9fe4-d7c5-46dc-b1db-9aa01ddebdb9

</td></tr></table>

<details>
<summary>Details</summary>

Blends colors along edge contours instead of blurring across them, softening stair-steps and hard transitions while keeping edges crisp. Flat areas and gentle gradients stay unchanged.

**Techniques**

- **Color** (default) blends both 3D contours and surface detail.
- **Hybrid** keeps full strength on 3D contours and half strength on surface detail.
- **Depth** limits blending to 3D contours.

**Hybrid** and **Depth** require ReShade's **Generic Depth** add-on; use **DisplayDepth** to verify depth alignment, if needed.

**Controls**

- **Amount** sets edge blending strength.
- **Radius** sets the stroke length along edges relative to screen height.
- **Threshold** sets the minimum edge strength to blend; lower values include finer detail and aliasing.

</details>

## Load Order

ReShade lists shaders alphabetically rather than by processing order. Arrange them in the order below, keeping AutoHDR, input calibration and base exposure shaders above `SD_Umbra`:

| Order | Shaders | Why |
| :--- | :--- | :--- |
| 1 | [`SD_Umbra`](#sd_umbra) | Sets pure-black floor before later contrast or color curves stretch washed-out shadows |
| 2 | [`SD_Contrast`](#sd_contrast) | Balances exposure before color passes scale individual RGB channels |
| 3 | [`SD_Polarizer`](#sd_polarizer), [`SD_SubSat`](#sd_subsat) | Works on settled tonal balance; put `SD_Polarizer` above `SD_SubSat` |
| 4 | [`SD_BleachBypass`](#sd_bleachbypass) | Applies contrast and color stylization before glow |
| 5 | [`SD_Orton`](#sd_orton) | Reads final highlights and darks so downstream passes do not skew blur falloff |
| 6 | Sharpening (such as Lilium's RCAS) | Recovers micro-texture softened by `SD_Orton` |
| 7 | [`SD_Sfumato`](#sd_sfumato) | Smooths contour aliasing and sharpening halos without getting re-sharpened |
| 8 | Finishing passes (DoF, lens, film grain, dithering) | Stops optical blur and grain from steering edge detection |
| 9 | SDR-only effects | Clamps to `[0, 1]` at the end instead of clipping HDR peaks and wide gamut early |

## HDR Notes

Both SDR and HDR are supported, with ReShade detecting the active color space
and shaders adapting automatically.

In scRGB and HDR10, all shaders target the ITU-R BT.2408 default of 203 nits.
To match a custom reference white, set `SD_REFERENCE_WHITE=203.0`
(replacing `203.0` with your target nits) in ReShade's Global Preprocessor Definitions.
HLG maps reference white to `0.265` scene linear light per ITU-R BT.2408.

## Support

Thanks for stopping by! If you have the means and feel like
supporting my questionable tinkering financially, you can chip in here:

- [**Tip Jar**](https://send.monobank.ua/jar/3maQ1jeZKB) (Card, Apple Pay, Google Pay)
- **Solana** (SOL, USDC, USDT):
  ```text
  FRavTdSuQ2czFqMsuj7xW9QNJdJoUxx3rMWhdmQDRh3G
  ```

## License

[MPL 2.0](LICENSE) © 2026 Starodubysko
