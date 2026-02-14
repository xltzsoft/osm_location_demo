# Proposal: beautify-app-icon

## Motivation

The current app icon for Velo uses a simple "V" logo on a teal gradient background. While functional, it lacks the polish and visual impact expected of a modern mobile app. A more refined, professional icon will improve the app's presence on the home screen and app drawer, making it feel more premium and aligned with modern design trends.

## Scope

- **What**: Generate a new, visually stunning app icon for Velo and deploy it across all Android mipmap densities (mdpi through xxxhdpi).
- **Why**: A beautiful app icon is the first impression users have. The current icon could be more polished with better gradients, depth, and detail to convey the app's purpose (GPS tracking & speedometer) at a glance.

## New Capabilities

- `app-icon`: Design and generation of a polished, modern app icon for the Velo app

## Impacted Capabilities

_(none — this change only affects static icon assets)_

## Impact

- `android/app/src/main/res/mipmap-mdpi/ic_launcher.png` (48×48)
- `android/app/src/main/res/mipmap-hdpi/ic_launcher.png` (72×72)
- `android/app/src/main/res/mipmap-xhdpi/ic_launcher.png` (96×96)
- `android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png` (144×144)
- `android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png` (192×192)
