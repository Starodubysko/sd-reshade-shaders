### ReShade shaders I missed having or was curious enough to make ✨

[![ReShade](https://img.shields.io/badge/ReShade-5.2+-E76F51.svg)](https://reshade.me)
[![Compatibility](https://img.shields.io/badge/Compatibility-SDR%20%26%20HDR-2EA043.svg)](#hdr-notes)
[![License](https://img.shields.io/badge/License-MPL%202.0-0969DA.svg)](LICENSE)

> [!NOTE]
> Coded by LLM agents, yet shaped and thoroughly tested by someone
> with a love for color grading, some technical knowledge, and a dream.
> If you spot any quirks on your setup or have feedback, feel free to hit me up on
> [Discord](https://discord.com/users/831237483031167038),
> open an [issue](https://github.com/Starodubysko/sd-reshade-shaders/issues) or
> [pull request](https://github.com/Starodubysko/sd-reshade-shaders/pulls) =)

[Installation](#installation) · [Shaders](#shaders) · [Load Order](#load-order) · [HDR Notes](#hdr-notes) · [Support](#support)

## Installation

Requires ReShade 5.2+ for automatic HDR color space detection; earlier ReShade versions default to SDR.
Works in all modern games (DirectX 10/11/12, Vulkan and OpenGL); only older DirectX 9 games are unsupported.

### RHI

[**RHI**](https://theultraplace.com/tools/rhi/) installs this pack alongside other curated packs and syncs repository updates into your game folders automatically:

- Open **Shaders & Addons → Global Shaders** and enable **SD Shaders by Starodubysko** under **Extra**.

### Manual

1. Clone or [download](https://github.com/Starodubysko/sd-reshade-shaders/archive/refs/heads/main.zip) this repository.
2. Copy `Shaders/SDFX` or individual `.fx` files into `reshade-shaders/Shaders`
   in your ReShade installation, usually inside the game folder.

In the game, open the ReShade overlay (**Home** tab), enable the shaders and arrange them using the [load order](#load-order). Reload the effects if the game was already running.

## Shaders

[`SD_Umbra`](#sd_umbra) · [`SD_Contrast`](#sd_contrast) · [`SD_Polarizer`](#sd_polarizer) · [`SD_Infrared`](#sd_infrared) · [`SD_Harmony`](#sd_harmony) · [`SD_SubSat`](#sd_subsat) · [`SD_BleachBypass`](#sd_bleachbypass) · [`SD_Orton`](#sd_orton) · [`SD_Sfumato`](#sd_sfumato)

### `SD_Umbra`

> Deepens shadows and lowers washed-out black levels while keeping midtones and highlights unchanged.

<table><tr><td width="560">

https://github.com/user-attachments/assets/699ebd5f-b97a-4858-89bc-13bbdcc992fc

</td></tr></table>

<details>
<summary>Details</summary>

Shadow darkening tapers off near pure black to keep fine detail visible. Saturated colors are judged by their brightest channel so vivid hues are not treated as shadows.

**Controls**

- **Amount** sets shadow darkening strength.
- **Range** sets how far the effect extends from deep shadows toward midtones.
- **Black Point** lowers washed-out black levels to zero; high values clip near-black detail.
- **Channel Mix** darkens RGB uniformly at 0 and each channel separately at 1 to increase shadow saturation.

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

https://github.com/user-attachments/assets/f9173a72-19d3-482a-a1f8-63b0fe76667b

</td></tr></table>

<details>
<summary>Details</summary>

Cuts surface glare and deepens hazy colors. Fully saturated colors stay unchanged, while deep shadows and red-dominant hues respond more gently to protect skin tones and warm light.

**Controls**

- **Amount** sets polarization strength.
- **Shadow Rolloff** reduces the effect in shadows.

</details>

### `SD_Infrared`

> Approximates false-color and monochrome infrared filters while keeping neutral tones unchanged.

<table><tr><td width="560">

https://github.com/user-attachments/assets/6480ff8b-a9d1-4c5e-b4d3-549f534afcfe

</td></tr></table>

<details>
<summary>Details</summary>

Estimates near-infrared reflectance from scene hues, brightening sunlit foliage while darkening blue skies and water. Pure black and neutral grays stay unchanged (except distant haze darkened by Depth Assist or B&W split toning from Color Shift).

**Controls**

- **Filter** selects the infrared look:
  - **590 nm**, **665 nm** and **720 nm** render channel-swapped false color from golden foliage to frosty white against blue skies.
  - **720 nm (B&W)** and **850 nm (B&W)** render high-contrast monochrome with bright foliage and dark skies.
  - **Aerochrome 1443** (default) shifts foliage to crimson, reds to gold and skies to cyan.
  - **IR Chrome** shifts foliage to crimson while keeping skies azure and skin natural.

  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://github.com/user-attachments/assets/06c5b379-8b9e-4c0f-98a3-fd42a8b38a5e">
    <source media="(prefers-color-scheme: light)" srcset="https://github.com/user-attachments/assets/d57d2fd3-7252-4074-9afe-4628c0659523">
    <img width="720" alt="SD_Infrared filter presets" src="https://github.com/user-attachments/assets/06c5b379-8b9e-4c0f-98a3-fd42a8b38a5e">
  </picture>

- **Amount** sets infrared filter strength.
- **Color Shift** rotates warm hues across gold, coral, pink and scarlet in color filters; in B&W filters, it adds subtle warm or cool split toning.
- **Preserve Luma** lets brightness shift with the filter at 0 and restores darkened tones at 1 while keeping infrared foliage bright.
- **Advanced / Foliage Boost** brightens green tones to approximate infrared foliage reflectance.
- **Advanced / Darken Blues** darkens blue and cyan tones, especially clear skies and water.
- **Advanced / Skin Glow** brightens and gently softens skin tones for an infrared portrait glow; keep at 0 for scenes without characters.
- **Advanced / Depth Assist** (off by default) uses the depth buffer to focus blue darkening on distant skies and cut far haze. Requires ReShade's **Generic Depth** add-on; use `DisplayDepth.fx` to verify depth alignment.

</details>

### `SD_Harmony`

> Unifies scattered hues into a harmonic palette while keeping neutral tones unchanged.

<table><tr><td width="560">

https://github.com/user-attachments/assets/13cb5707-cfaa-43aa-82d6-6e6ad7e5be45

</td></tr></table>

<details>
<summary>Details</summary>

Pulls hues toward the selected palette and softens clashing colors without shifting perceived brightness in Natural mode. Colors already in the palette stay unchanged; automatic scene tracking adapts smoothly over time.

**Techniques**

- **Natural** (default) aligns existing colors without boosting saturation.
- **Stylized** pulls harder, slightly darkens clashing hues and boosts faint palette colors.

**Controls**

- **Harmony** sets the palette layout:
  - **Complementary** (default) pairs two opposite hue families.
  - **Analogous** gathers hues into one family.
  - **Split-Complementary** pairs a main hue with two accents near its opposite.
  - **Triadic** balances three evenly spaced hue families.

  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://github.com/user-attachments/assets/636b7af2-dabc-476e-aeb9-3ef7df13d2c0">
    <source media="(prefers-color-scheme: light)" srcset="https://github.com/user-attachments/assets/3404f5a1-449c-43a8-8048-70a81299cb66">
    <img width="720" alt="SD_Harmony palette layouts" src="https://github.com/user-attachments/assets/636b7af2-dabc-476e-aeb9-3ef7df13d2c0">
  </picture>

- **Amount** sets harmony strength.
- **Key Color** follows the scene automatically when set to any gray; selecting a color locks the palette to its hue.
- **Advanced / Skin Protect** reduces palette pull on skin tones.
- **Advanced / Freeze Palette** holds the current automatic palette across camera moves.

</details>

### `SD_SubSat`

> Darkens or softens saturated colors while keeping neutral tones unchanged.

<table><tr><td width="560">

https://github.com/user-attachments/assets/cf5ebc0c-cd7c-4acf-b96e-7db0d0c01c8d

</td></tr></table>

<details>
<summary>Details</summary>

Unlike standard saturation, which brightens colors, **SD Subtractive Saturation** deepens vivid hues by darkening them so they gain density without glowing or clipping. Softening desaturates and gently brightens the most vivid colors into pastels while leaving muted colors nearly unchanged.

**Controls**

- **Amount** darkens saturated colors above 0 and softens them into pastels below 0.
- **Separation** applies the effect evenly across channels and saturation levels at 0 and focuses on highly saturated colors with wider channel separation at 1.
- **Preserve Luma** lets brightness shift with the effect at 0 and preserves perceived brightness at 1.
- **Range** sets how far the effect extends from dark toward bright colors.
- **Highlight Rolloff** reduces the effect on bright peaks and HDR highlights.

</details>

### `SD_BleachBypass`

> Increases contrast, deepens shadows and mutes color for a bleach-bypass film look.

<table><tr><td width="560">

https://github.com/user-attachments/assets/d3e7a6bf-b557-4e44-b2d2-1f1ae69d4f81

</td></tr></table>

<details>
<summary>Details</summary>

Models silver-retention film processing, darkening saturated colors as it desaturates them. Pure black stays exact, neutral reference white stays unchanged and highlights roll off smoothly.

**Techniques**

- **Subtle** (default) protects amber and skin tones, mutes green and cyan hues and gently deepens shadows.
- **Balanced** deepens shadows and lower midtones with uniform desaturation and color darkening.
- **Intense** combines deep shadows, lifted upper midtones and strong desaturation.
- **Color** skips neutral contrast and applies only desaturation, color darkening and Tone.

**Controls**

- **Amount** sets contrast and desaturation strength.
- **Tone** applies no tint at **Neutral** (default) or tints shadows and midtones with **Cool** (steel blue), **Warm** (amber) or **Emerald** (cyan-green), leaving pure black and reference white untinted.
- **Tone Amount** sets tint strength independently of Amount.

</details>

### `SD_Orton`

> Blends the image with an overexposed out-of-focus copy for a soft glow and deep shadows.

<table><tr><td width="560">

https://github.com/user-attachments/assets/7cb06d05-64e1-4fec-97a3-444f0cc854d8

</td></tr></table>

<details>
<summary>Details</summary>

Bright areas bloom softly into their surroundings while broad shadows deepen and colors gain density. Flat areas at or above reference white stay unchanged; small isolated highlights dim slightly against dark backgrounds.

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

https://github.com/user-attachments/assets/5320f77e-1882-4edc-b6a6-e6d649e22fa2

</td></tr></table>

<details>
<summary>Details</summary>

Blends colors along contours instead of blurring across them, softening stair-steps and hard transitions while keeping edges crisp. Flat areas and gentle gradients stay unchanged.

**Techniques**

- **Color** (default) blends both 3D contours and surface detail.
- **Hybrid** keeps full strength on 3D contours and half strength on surface detail.
- **Depth** limits blending to 3D contours.

**Hybrid** and **Depth** require ReShade's **Generic Depth** add-on; use `DisplayDepth.fx` to verify depth alignment.

**Controls**

- **Amount** sets edge blending strength.
- **Radius** sets the stroke length along edges relative to screen height.
- **Threshold** sets the minimum edge strength to blend; lower values include finer detail and aliasing.

</details>

## Load Order

ReShade sorts newly loaded shaders alphabetically, then runs enabled effects top to bottom. Arrange them in the order below, keeping AutoHDR, input calibration and base exposure shaders above `SD_Umbra`:

| Order | Shaders | Why |
| :--- | :--- | :--- |
| 1 | [`SD_Umbra`](#sd_umbra) | Fixes washed-out black levels before later contrast or color curves stretch them |
| 2 | [`SD_Contrast`](#sd_contrast) | Sets tonal contrast before color passes read shadow and highlight balance |
| 3 | [`SD_Polarizer`](#sd_polarizer) | Cuts surface glare so later color passes read underlying hues |
| 4 | [`SD_Infrared`](#sd_infrared) | Reads natural scene hues for foliage, sky and skin before later passes shift or mute them |
| 5 | [`SD_Harmony`](#sd_harmony) | Aligns hues before darkening or film passes mute and shift them |
| 6 | [`SD_SubSat`](#sd_subsat) (SD Subtractive Saturation) | Adjusts harmonized colors without skewing `SD_Harmony` hue detection |
| 7 | [`SD_BleachBypass`](#sd_bleachbypass) | Applies film contrast and desaturation before glow so bloom halos are not crushed |
| 8 | [`SD_Orton`](#sd_orton) | Blooms the graded image before sharpening restores softened micro-texture |
| 9 | Sharpening (such as Lilium's RCAS) | Recovers micro-texture softened by `SD_Orton` |
| 10 | [`SD_Sfumato`](#sd_sfumato) | Smooths contour aliasing and sharpening halos without getting re-sharpened |
| 11 | Finishing passes (DoF, lens, film grain, dithering) | Keeps optical blur, grain and dithering from steering `SD_Sfumato` edge detection |
| 12 | SDR-only effects | Prevents `[0, 1]` clamping from clipping HDR peaks and wide gamut in earlier passes |

## HDR Notes

Shaders detect SDR, scRGB, HDR10 and HLG color spaces automatically via ReShade.
Place these shaders after RenoDX, AutoHDR or Special K inverse tonemapping and before SDR-only effects.

In scRGB and HDR10, all shaders target the ITU-R BT.2408 default of 203 nits.
To match a custom reference white, set `SD_REFERENCE_WHITE` to your target nits
(for example, `SD_REFERENCE_WHITE=250`) in ReShade's Global Preprocessor Definitions.
HLG maps reference white to `0.265` scene linear light per ITU-R BT.2408.

Several sliders support `Ctrl+Click` to enter values beyond their default range while keeping response smooth across SDR and HDR.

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
