# Epsilon Chess Mac distribution review

After building the universal engine XCFramework, run scripts/bundle-app.sh.
The SwiftPM ZIP path builds the host separately for arm64 and x86_64 and
merges the executables. The engine is linked statically and the standalone
epsilon-engine helper is also universal. Keep the Cargo release version, override
BUILD per upload, exclude development labels and verify the generated AppIcon.
The current signature is ad hoc. Retain the relocation and UCI checks in
verify-mac-zip.py. The alternate project.yml builds ChessCore as a framework.
Inventory and sign that framework before its host if using that path. This
preflight deliberately covers only the SwiftPM layout.

For Store review, reconcile GPLv3 distribution rights and terms with counsel,
restrict or redesign external UCI executable selection and tournament launches,
test the bundled child in the sandbox, and retain access to user-selected PGN
files through scoped URLs. Review CA92.1 against actual defaults usage and
reassess file timestamps, diagnostics and online services. The template assumes
offline play without purchase flows or network access.

## Universal build requirements

Use macOS with Xcode, Python 3 and both aarch64-apple-darwin and
x86_64-apple-darwin Rust targets available. The packaging check inspects
the extracted app, requires both slices in every Mach-O, and rejects minimum
versions above macOS 14.0, extra code, symlinks and non-system dependencies.
These builds use disposable ad hoc signatures only. The release workflow stages
only the standalone engines and publishes them with their checksums. The app
ZIP stays out of GitHub Releases.
Run native Intel acceptance tests separately from translated tests on Apple silicon.

## Read-only rehearsal

From the directory containing mac_preflight.py, run
`python3 -B test_mac_preflight.py`, then
`python3 mac_preflight.py "/path/to/Product.app" --channel direct --version 1.2.3 --build 4`.
Supply the actual expected release and increasing build number from the release ledger.
Both slices are mandatory, even with a legacy --arch argument. Use --channel store
for the separate sandbox candidate. This is a conservative structural check of
trusted staging output. It does not certify the artwork, release provenance,
privacy declarations, signatures or eligibility. Review any new nested code before
expanding the list. Never run the candidate to identify it.

The xcconfig files are disconnected templates for an eventual Xcode Release
configuration rooted at the repository. Existing command-line builds ignore them.
Confirm team, registered identifiers, minimum OS, per-slice deployment targets,
version, build, 1024 px icon and all sizes before signing. Inspect every executable
with lipo -archs, vtool -show-build and otool -L for support across the advertised
machines and absence of developer-local library paths. Stage from clean release
outputs. Do not promote test packages.

## Direct download only

1. After separate approval, sign the listed helper first if present, with its own
   unique identifier, then the app with Developer ID Application. Use
   `codesign --options runtime --timestamp` on each. Start with no entitlements.
   Never deep-sign. Verify every component with `codesign --verify --strict`
   and the app also with --deep. Inspect `codesign -dvvv` and
   `codesign -d --entitlements :-` for the expected team, certificate, runtime,
   secure Timestamp and absence of debug or library-validation exceptions.
2. Create a temporary ZIP with `ditto -c -k --keepParent` around the app.
   An authorized operator submits it via `xcrun notarytool submit` with
   --wait --output-format json and an approved keychain profile. Require success,
   match the submission ID to the recorded input digest and review the service log.
   Pass --notary-json result.json --submission-id ID to the direct preflight to
   check a saved response. It cannot authenticate the file or bind it to a build.
   Stop on timeout, missing evidence or any status except Accepted.
3. Run `xcrun stapler staple` and `xcrun stapler validate` on the app, then
   rebuild the final ZIP. ZIPs do not support stapling. Extract to a different
   path with ditto, repeat signature and staple checks and require
   `spctl --assess --type execute --verbose=4` on the app. Test a quarantined
   download offline on clean supported Macs, including the helper, then hash
   the final archive. No upload or release automation is provided.

## Mac App Store only

Use a distinct archive with Apple Distribution and matching App Store Connect
profiles for the registered team and capabilities. Use Mac Installer Distribution
for a Store installer if needed. Validate in Xcode before any approved submission.
Keep the app sandboxed. Review proposed entitlements against actual features.
For each bundled child process use only sandbox and inherit from StoreHelper.entitlements
when present. Do not grant the child the host's file or network entitlements.
Test open/save panels, security-scoped bookmarks for retained access, relaunch,
migration and denial cases. Disable self-updates and external code delivery.
Review digital goods under guideline 3.1 for each storefront. Audit app and SDK
required-reason APIs, collected data, tracking, privacy disclosures, usage strings
and the archive privacy report. Never infer no collection from offline tests.

See Apple's [notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution),
[stapling workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow),
[sandboxed helpers](https://developer.apple.com/documentation/xcode/embedding-a-helper-tool-in-a-sandboxed-app),
[privacy manifests](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files)
and [review guidelines](https://developer.apple.com/app-store/review/guidelines/) sections 2.4.5, 3.1 and 5.1.

## Direct installer staging (EPSILON-649)

The separate manual PKG path takes a trusted, clean SwiftPM universal app from
the bundle and relocation checks above. It never uses the engine release job.
Only after separate authorization on a signing Mac, set the two full Developer
ID certificate names and a notarytool keychain profile. Use a new private output
directory outside the checkout. This command signs and submits to Apple.

```sh
python3 -B scripts/stage_mac_installer.py 'build/Epsilon Chess.app' "$OUTPUT" \
  --version "$VERSION" --build "$BUILD" --team "$TEAM_ID" \
  --application "$APPLICATION_IDENTITY" --installer "$INSTALLER_IDENTITY" \
  --profile "$NOTARY_PROFILE" --sign-and-submit
```

Only the PKG is stapled in this flow. Discard failed candidates. Review the
submission and installed signatures, hardened runtime and entitlements. Test
quarantined offline installation, upgrade, launch and helper on native Intel and
Apple silicon Macs. Independently compare `shasum -a 256` of the final PKG with
the .pkg.json record. Staging always leaves approved false.

The website supports **public** releases only. Never authorize a restricted
build. After separate release review, the operator would put the exact PKG
in the site's private Netlify Blobs store `mac-installers` keyed by lowercase
SHA-256 and supply the reviewed JSON record with approved true as the protected
production build variable `MAC_PUBLIC_APPROVAL`. This variable is the trust
anchor. Do not source it from the store, repository or preview contexts.
Build from a clean checkout. The local mac-installer build plugin uses the
Netlify-provided Blobs context without a personal access token. A fresh production build
is needed for activation or removal, including after clearing the variable.
The site emits a public static `/downloads/<sha256>/<filename>` file and hero link together only
after digest verification. Previous deploys may retain public files. Verify a
200 GET without redirects on epsilonchess.org, attachment and nosniff headers,
and the downloaded digest before announcing availability.
