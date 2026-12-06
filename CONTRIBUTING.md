# Contributing to ISORecorder

Bug reports and pull requests are welcome. For recording or discovery issues, include your OS version, the source type, what you expected, and steps to reproduce it. If you include logs or screenshots, remove hostnames, recording paths, and other details you want to keep private.

## Set up a development build

1. Install Xcode. The project has been built with Xcode 27.2, and the shared package uses Swift tools version 6.2.
2. Install the [NDI SDK for Apple](https://ndi.video/for-developers/ndi-sdk/download/) at `/Library/NDI SDK for Apple/`. Xcode uses it to build from source and embeds the NDI runtime in the Mac app.
3. Clone this repository and open `ISORecorder.xcworkspace`. Xcode resolves the Swift package dependencies, including [swift-ndi](https://github.com/davbeck/swift-ndi) and [swift-propresenter](https://github.com/davbeck/swift-propresenter).
4. Select **ISORecorder** to run the recorder or **ISORemote** to run the companion app. Allow the AppConfig build plug-in when Xcode prompts. If Xcode asks for signing, select your own development team under **Signing & Capabilities** for the target you’re running. ISORemote targets macOS 26 and iOS 26 or later.

Run this command from the repository root to build the recorder.

```sh
xcodebuild build -workspace ISORecorder.xcworkspace -scheme ISORecorder
```

Crash reporting is off by default. To enable it for your own builds, set `sentryDsn` in a root-level `config.debug.json` or `config.release.json`. Git ignores both override files.

## Package a macOS release

Archive the **ISORecorder** scheme and export it for Developer ID distribution. Before uploading the ZIP to GitHub, verify that the notarized app contains `Contents/Frameworks/libndi.dylib`. Include the NDI SDK’s `licenses/libndi_licenses.txt` with the download.

## Test and format

Install FFmpeg so `ffprobe` is on your `PATH` for media-writing tests. Install [Mint](https://github.com/yonaskolb/Mint) to run the pinned SwiftFormat version.

```sh
xcodebuild test -workspace ISORecorder.xcworkspace -scheme ISORecorder -destination 'platform=macOS'
bin/format
```

Use `-only-testing:ISORecorderSharedTests/SuiteName` to run a single suite while iterating. Run the full workspace suite for changes that span multiple features. For a capture or remote-control change, describe any hardware you tested with in the pull request.

Keep reusable recording, configuration, and UI code in `Packages/ISORecorderShared`. The app targets handle platform integration. Use Swift Testing and dependency-controlled clocks, dates, and mocks. Preserve decoding for existing configurations and cover migrations when persisted settings change.
