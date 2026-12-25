# Messenger macOS DMG releases

Build and publish from the Mac with `./scripts/release_local.sh`. Run it from a clean `main` already pushed to `origin/main`. It runs Swift and Go checks, builds a universal ad hoc signed DMG, uploads a draft GitHub Release, and dispatches an Ubuntu workflow to sign the DMG and publish the release and Sparkle feed.

The workflow uses the existing `SPARKLE_PRIVATE_KEY` GitHub Actions secret. It checks that the derived public key matches `SUPublicEDKey` before publishing. The private key stays in GitHub. A signing failure leaves the release as a draft. Monitor the dispatched workflow in GitHub Actions.

Each release increments the final part of the displayed version by default. Set `MESSENGER_RELEASE_VERSION=1.1.0` when running `./scripts/release_local.sh` to choose a different version. Edit `MessengerReleaseChannel` in `Resources/Info.plist` to change the channel. The script selects a build number above existing release tags and the previous macOS workflow run number. Pushes to main no longer start a macOS build. The macOS workflow remains available for pull requests and manual checks.

The app checks the Sparkle appcast at launch and every six hours. When a newer DMG exists, the blue button above the sidebar avatar opens Sparkle's download and installation flow. The app can also check from the Messenger menu.

Requirements include Xcode with Swift 6, Go as specified in `Backend/go.mod`, GitHub CLI authenticated with release and workflow access, and the matching Sparkle secret configured in GitHub Actions.

## macOS security

Ad hoc signing does not establish an Apple verified developer identity. Gatekeeper may block the first launch of a downloaded app. macOS may offer Open Anyway in System Settings → Privacy & Security after an attempted launch. This option depends on system policy. Sparkle verifies the DMG using EdDSA. Installation with ad hoc signatures should be verified on target Macs.

For distribution with a trusted Developer ID and Apple notarization, a paid Apple Developer Program membership and signing configuration would be needed. The current workflow does not perform Apple notarization.

## Local DMG

Run `./build.sh` or `./scripts/build_app.sh` to build the app, then `./scripts/package_dmg.sh` to create `build/Messenger-macos.dmg`.

Local builds use the newest displayed version from the plist, update feed, and cached release tags. The channel comes from the plist. The build number comes from the Sparkle update feed. If the feed is unavailable, the script uses the highest cached release tag and the plist build number. Fetch tags to refresh that fallback with `git fetch --tags`.

The release script supplies `MESSENGER_BUILD_NUMBER` explicitly for each new release. The Settings page displays the version and channel embedded in the app.
