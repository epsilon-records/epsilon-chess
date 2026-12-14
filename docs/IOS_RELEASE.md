# iOS build and App Store release preparation

Epsilon Chess has a shared SwiftUI application target for iOS 17 and macOS 14+. The Rust engine is packaged as a multi-platform XCFramework with macOS, iOS device, and iOS Simulator slices.

## Build locally

```bash
scripts/build-engine.sh
scripts/prepare-ios-assets.sh
brew install xcodegen
xcodegen generate
xcodebuild -project EpsilonChess.xcodeproj -scheme EpsilonChess-iOS \
  -destination 'generic/platform=iOS Simulator' build
```

The `iOS build` GitHub Actions workflow builds the Simulator app and creates an unsigned device archive on every pull request. The archive is a release-build validation artifact; it is not installable on customer devices or uploadable to App Store Connect until it is signed.

## Required before App Store submission

1. Register the App ID `com.epsilonrecords.chess.ios` in the Apple Developer account.
2. Configure the App Store Connect app record, SKU, age rating, privacy answers, availability, pricing, and product metadata.
3. Add an Apple Distribution certificate and App Store provisioning profile, or configure automatic signing with the Apple Developer team.
4. Add protected GitHub Actions secrets for the Apple team ID and signing credentials. For automated upload, also configure an App Store Connect API key (issuer ID, key ID, and private key).
5. Provide final App Store screenshots, description, keywords, support URL, privacy policy URL, and review notes.
6. Run on physical iPhone and iPad hardware, validate VoiceOver, orientation, safe areas, performance, and engine behavior, then submit through App Store Connect/TestFlight.

No signing credentials or App Store Connect account actions are included in this repository workflow. The workflow deliberately does not attempt to submit an unsigned build.
