# Design: beautify-app-icon

## Context

Velo is a GPS Tracking & Speedometer Flutter app (package: `cn.stzo.velo`). The current app icon features a stylized "V" on a teal-to-dark gradient background with rounded corners. The goal is to replace it with a more polished, modern icon that better represents the app's cycling/speed-tracking purpose.

## Goals / Constraints

- Generate a visually stunning, modern app icon using AI image generation
- Maintain the "V" / Velo brand identity and cycling/speed theme
- Output at all 5 Android mipmap densities (48px to 192px)
- Use a script-based approach for reproducibility
- The icon should feature a dynamic, premium feel with depth and gradients

## Approach

### 1. Icon Generation via AI

Use the `generate_image` tool to create a high-quality app icon with the following design direction:

- **Theme**: Modern cycling/speedometer app — conveying speed, motion, and technology
- **Style**: Glossy/gradient, with depth and subtle lighting effects
- **Colors**: Rich teal/cyan gradients transitioning to deep navy/dark blue (keeping the existing brand palette)
- **Motif**: Stylized "V" with speed/motion elements (e.g., wind trails, speedometer arc, or road lines)
- **Shape**: Rounded square (Android adaptive icon standard)
- **Resolution**: Generate at highest quality, then resize

### 2. Icon Deployment

Resize the generated image to all required Android densities using Python (Pillow):

| Density   | Size   | Path                                           |
|-----------|--------|-------------------------------------------------|
| mdpi      | 48×48  | `android/app/src/main/res/mipmap-mdpi/ic_launcher.png`    |
| hdpi      | 72×72  | `android/app/src/main/res/mipmap-hdpi/ic_launcher.png`    |
| xhdpi     | 96×96  | `android/app/src/main/res/mipmap-xhdpi/ic_launcher.png`   |
| xxhdpi    | 144×144| `android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png`  |
| xxxhdpi   | 192×192| `android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png` |

### 3. Toolchain

- **Image generation**: `generate_image` tool (AI-based)
- **Resizing**: Python script with Pillow (`PIL`) for high-quality downscaling (LANCZOS)
- No changes to Dart code, pubspec.yaml, or AndroidManifest.xml needed

## Risks / Trade-offs

- **AI generation quality**: The generated icon may need iteration to achieve the desired look. Multiple attempts may be needed.
- **No adaptive icon layers**: This approach replaces the legacy `ic_launcher.png` only; adaptive icon foreground/background layers are not modified (acceptable for this scope).
