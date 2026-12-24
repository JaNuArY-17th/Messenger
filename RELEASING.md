# Messenger macOS DMG releases

Pushes to `main` build a universal app for Apple Silicon and Intel, sign it ad hoc, package it as `Messenger-macos.dmg`, and publish a GitHub Release. Pull requests and the other configured branch produce an Actions artifact only. No Apple account or repository signing secrets are required. GitHub Actions uses its built-in token to publish releases.

Edit `CFBundleShortVersionString` and `MessengerReleaseChannel` in `Resources/Info.plist` to change the displayed version. The initial version is `1.0.0 (beta)`. CI sets `CFBundleVersion` from the workflow run number plus one. Keep the workflow file and its run counter so installed apps can identify newer builds.

The app checks the Sparkle appcast at launch, every six hours, and after waking with a 15 minute minimum interval. When a newer DMG exists, the blue button above the sidebar avatar appears. Clicking it opens Sparkle's download and installation flow. The app can also check from the Messenger menu.

CI signs each DMG with `SPARKLE_PRIVATE_KEY` and publishes `appcast.xml` to the `update-feed` release. The private EdDSA key is stored in GitHub Actions Secrets and in the local login Keychain under `com.local.messengernative.release`. Keep a secure backup and retain the matching `SUPublicEDKey` in the plist. Sparkle does not issue keys through a website.

## macOS security

Ad hoc signing does not establish an Apple verified developer identity. Gatekeeper may block the first launch of a downloaded app. macOS may offer Open Anyway in System Settings → Privacy & Security after an attempted launch. This option depends on system policy. Sparkle verifies the DMG using EdDSA. Installation with ad hoc signatures should be verified on target Macs.

For distribution with a trusted Developer ID and Apple notarization, a paid Apple Developer Program membership and signing configuration would be needed. The current workflow does not perform Apple notarization.

## Local DMG

Run `./scripts/build_app.sh` and then `./scripts/package_dmg.sh`. The image is written to `build/Messenger-macos.dmg` and includes an Applications link.
