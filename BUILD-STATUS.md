# Build status — LockScreenBG 3.0.1

## Performance patch in this source tree

- Still images and GIFs are downsampled and decoded asynchronously; stale image requests cancel while decoding so a newly selected asset is not queued behind old GIF work.
- Lock-screen video frame conversion runs on a serial worker queue, drops backlogged frames, caps render dimensions, and requests bi-planar output.
- Scene refresh work is throttled outside preference and lifecycle changes; card refresh uses weakly tracked live cells rather than rescanning every SpringBoard window.
- Control Center teardown checks the presented container's on-screen intersection. Audible video playback is coordinated through one owner to prevent notification backgrounds from competing.
- Logos preprocessing and Objective-C++ syntax checks passed locally for arm64 and arm64e against the iPhoneOS 16.5 SDK. Full local packaging is unavailable in this Linux environment because its bundled Clang++ aborts with `std::system_error`; macOS GitHub Actions build is pending.
- These changes have not been installed or runtime-tested on a device. The compatibility target remains iOS/iPadOS 15.0–17.3, not an all-device test claim.

## Prior release baseline

- Public source repository: https://github.com/Jsxl-png/LockScreenBG
- Previous device-untested prerelease: https://github.com/Jsxl-png/LockScreenBG/releases/tag/v3.0.0-beta.1
- The 3.0.1 Rootless and RootHide packages are not released until the new macOS build and package checks succeed.

The GitHub Actions workflow is the supported package build path. It builds `rootless` and `roothide` independently on macOS and uploads each package as an artifact.
