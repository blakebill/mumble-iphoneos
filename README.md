# Mumble for iOS

Low-latency, high-quality open-source voice and text chat client for iPhone and iPad.
This application pairs [libmumble](https://github.com/mumble-voip/libmumble) with an
application-owned Objective-C++20 / Objective-C / Swift runtime and Apple-native
system frameworks. Legacy MumbleKit, FMDB, and SpeexDSP dependencies have been removed.

## Highlights

- **Native iOS Audio (`AVAudioEngine` & `Accelerate`)**: Real-time `AVAudioSinkNode`
  capture, 48 kHz Opus encoding and decoding (mono, stereo, and 3D positional
  playback), Apple Voice Processing (`VoiceChat` echo cancellation, noise suppression,
  automatic gain control, system microphone modes, and muted-speech reminders),
  iOS 18.2+ hardware echo-cancelled input in Original Sound mode, `Accelerate`
  (`vDSP`) spectral SNR voice-activity detection with 40 ms pre-roll, per-user
  0%–200% soft-limited volume, sidetone, and Hi-Fi Bluetooth A2DP + built-in
  microphone split routing (with optional HFP).
- **Resilient Transport (`libmumble` & `Network.framework`)**: Mutual TLS 1.2/1.3
  control channel and OCB2-AES128 UDP voice with TCP fallback, pre-1.5 and 1.5+
  Opus wire compatibility, RFC 8305 Happy Eyeballs IPv4/IPv6 fast failover,
  `Network.framework` (`nw_path_monitor_t`) Wi-Fi/cellular handoff and bounded
  session recovery, `nw_connection_t` background UDP server queries, and Bonjour
  (`_mumble._tcp`) LAN discovery.
- **Modern UIKit, Live Activities & Localization**: Adaptive single- and dual-column
  layouts for iPhone and iPad, layered Liquid Glass `AppIcon.icon`, Live Activities /
  Dynamic Island and Home Screen / Lock Screen widgets (`MumbleWidgets`), rich chat
  with image attachments, Quick Look previews, link cards, replies, and message
  effects, localized across 12 languages (`da`, `de`, `en`, `es`, `fr`, `it`, `ja`,
  `ko`, `pt-BR`, `ru`, `zh-Hans`, `zh-Hant`).
- **Native Storage & Keychain Security**: Direct iOS `SQLite3` (`-lsqlite3`) local
  databases with zero Git submodules, `Security.framework` Keychain-only server
  password and access-token storage (`MUCredentialStore`, device-bound items with
  automatic legacy SQL migration), RSA-2048/SHA-256 self-signed identity generation,
  PKCS#12 import/export, and SHA-256 server certificate pinning.

## Requirements

- Apple Silicon Mac (`arm64`), Xcode 27 or newer, iOS / iPadOS 18.0 or newer.
- CMake 3.24+, Ninja, `pkgconf`, and a bootstrapped [vcpkg](https://github.com/microsoft/vcpkg) checkout.
- Internet access for the initial dependency build (`openssl`, `opus`, `protobuf`).

Library sources are pinned in `Dependencies/libmumble`, and dependency versions are
locked by [`Dependencies/libmumble/vcpkg.json`](Dependencies/libmumble/vcpkg.json).
Builds target ARM64 iPhone/iPad (`ios-arm64`) and ARM64 Simulator (`ios-arm64-simulator`).

## Build

Clone the repository, install build tools, bootstrap the pinned `vcpkg` commit,
and build `libmumble.xcframework`:

```sh
brew install cmake ninja pkgconf
git clone https://github.com/microsoft/vcpkg.git /path/to/vcpkg
git -C /path/to/vcpkg checkout e456309491fd875487bf02b8a0dca76c1b1b00cc
/path/to/vcpkg/bootstrap-vcpkg.sh -disableMetrics
export VCPKG_ROOT=/path/to/vcpkg
bash Scripts/build-libmumble.sh
```

The generated `Dependencies/Generated/libmumble.xcframework` bundles static
libraries and headers targeting iOS 18.0, and refreshes third-party notices in
[`Resources/Legal.txt`](Resources/Legal.txt) from upstream license files. Generated
binaries are ignored by Git; rerun `Scripts/build-libmumble.sh` after changing
`Dependencies/libmumble` sources or `vcpkg.json`.

Open `Mumble.xcodeproj`, select the **Mumble** scheme, configure your signing team,
and build (`Debug` for development, `Release` for distribution and archiving).
For unsigned command-line builds:

```sh
xcodebuild -project Mumble.xcodeproj -scheme Mumble -configuration Debug -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Mumble.xcodeproj -scheme Mumble -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
```

## Testing

Run project integrity, localization, license, deterministic unit, and macOS backend
integration checks:

```sh
bash Scripts/test.sh integrity
bash Scripts/test.sh localizations
bash Scripts/test.sh licenses
bash Scripts/test.sh unit
bash Scripts/test.sh backend
```

- `LIBMUMBLE_BUILD_ROOT`, `LIBMUMBLE_TEST_ROOT`, and `LIBMUMBLE_BUILD_JOBS` control
  build directories and parallelism.
- `bash Scripts/test.sh unit` runs deterministic text-message, capture ring-buffer,
  adaptive jitter-buffer, VAD hold, and Happy Eyeballs checks without a Simulator.
- `bash Scripts/test.sh backend` runs loopback TLS, OCB2 voice encryption, reconnect,
  and UDP ping integration tests independently of the XCFramework.
- Architecture details, recovery rules, and physical-device checks are documented in
  [`Source/LibMumble/README.md`](Source/LibMumble/README.md).

The Simulator regression suite uses an isolated, ad-hoc signed app bundle so
Keychain and certificate checks have Simulator entitlements:

```sh
xcodebuild -project Mumble.xcodeproj -scheme Mumble -configuration Debug -sdk iphonesimulator \
  -derivedDataPath /tmp/mumble-tests \
  PRODUCT_BUNDLE_IDENTIFIER=com.rubycore.mumble.audio-lifecycle-tests \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
bash Scripts/test.sh simulator /tmp/mumble-tests/Build/Products/Debug-iphonesimulator/Mumble.app
```

The runner provisions and deletes its own Simulator devices, covering both
`AVAudioSession` activation paths, nonblocking audio-graph transitions and bounded
retries, server trees, SQLite message persistence and Quick Look previews, Keychain
credential migration, adaptive single/dual-column layout, and iPhone Duo checks
when a compatible Duo runtime is installed. Continuous integration runs on GitHub's
`xcode-27` runner image in [`.github/workflows/build.yml`](.github/workflows/build.yml)
and retains diagnostic artifacts for seven days.

## Credits & License

This project originates from the [Mumble for iOS application](https://github.com/mumble-voip/mumble-iphoneos).
Mumble is an open-source voice chat platform: [mumble.info](https://www.mumble.info/).

This unofficial fork is maintained by [Zheng Jiaxin (blakebill)](https://github.com/blakebill).
Developer and contributor credits are listed in [AUTHORS](AUTHORS) and
[CONTRIBUTORS](CONTRIBUTORS). Distributed under the BSD-style license in [LICENSE](LICENSE).
