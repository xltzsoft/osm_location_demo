# Tasks: beautify-app-icon

## Task 1: Generate New App Icon

Generate a polished, modern app icon using AI image generation.

**Design direction:**
- Modern cycling/speedometer app theme conveying speed and motion
- Rich teal/cyan to navy/dark blue gradient (consistent with existing brand)
- Stylized "V" or Velo motif with speed/motion elements
- Glossy, premium feel with depth and lighting effects
- Rounded square shape (Android standard)

**Output:** A single high-resolution PNG image (at least 512×512)

**Spec refs:** `app-icon#icon-visual-quality`

---

## Task 2: Resize and Deploy Icon to Android Resources

Resize the generated icon to all 5 Android mipmap densities and replace existing files.

**Steps:**
1. Use Python with Pillow to resize the generated image
2. Save to each mipmap directory with LANCZOS downscaling:
   - `mipmap-mdpi/ic_launcher.png` → 48×48
   - `mipmap-hdpi/ic_launcher.png` → 72×72
   - `mipmap-xhdpi/ic_launcher.png` → 96×96
   - `mipmap-xxhdpi/ic_launcher.png` → 144×144
   - `mipmap-xxxhdpi/ic_launcher.png` → 192×192

**Spec refs:** `app-icon#icon-density-coverage`

---

## Task 3: Verify Icon Deployment

Verify that all icon files are correctly placed and have the expected dimensions.

**Steps:**
1. Check file existence at all 5 mipmap paths
2. Verify image dimensions match expected sizes
3. Visually inspect the xxxhdpi icon to confirm quality
