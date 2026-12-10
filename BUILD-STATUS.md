# Build status — LockScreenBG 3.0.0

## Completed

- Target schemes are limited to `rootless` and `roothide`; `rootful` is rejected by the Makefile.
- Runtime syntax check passed for `arm64` and `arm64e` with the iPhoneOS 16.5 SDK.
- Preference sources passed Objective-C syntax checking with no remaining diagnostics; the two designated-initializer warnings have been fixed.
- Six scenes are wired through preferences, material assignment, diagnostics, runtime configuration, per-scene sound and volume settings.
- Control Center mounting is fail-closed: it requires a detected presented Control Center controller and a visible CCUI container.

## Cloud build verified

- Public source repository: https://github.com/Jsxl-png/LockScreenBG
- Build run 48480906576 completed successfully for both Rootless and RootHide, including package generation and artifact upload, from commit `e5a7c8dfb067ecce1a26600c2e781c3576273bf3`.
- Recovered source archives are checked against a per-file size and SHA-256 manifest. Earlier workspace ZIPs were incomplete despite passing ZIP CRC tests and are superseded.
- Prerelease published: https://github.com/Jsxl-png/LockScreenBG/releases/tag/v3.0.0-beta.1 — exact artifacts of successful run 48480906576.
- Both downloaded `.deb` files match the release SHA-256 checksums. Runtime and preferences each contain arm64 + arm64e slices, iOS minimum 15.0, and LC_CODE_SIGNATURE payloads. Rootless uses `/var/jb/Library`; the RootHide scheme uses its expected package-root-relative `Library` layout and `iphoneos-arm64e` package architecture.

## Not completed

- No device installation or runtime test was performed; iOS/iPadOS 15.0–17.3 is a compatibility target, not an all-device test claim.
- Local Linux compilation was not completed. The verified packages were built in GitHub-hosted macOS 15 jobs using the corresponding Theos forks.

The GitHub Actions workflow is the supported build path. It builds `rootless` and `roothide` independently on macOS and uploads each package as an artifact.
