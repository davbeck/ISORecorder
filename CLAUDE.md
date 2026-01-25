# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

ISORecorder is a macOS application for capturing and recording multiple video/audio sources (NDI feeds, webcams, microphones) with ProPresenter integration for automated capture control. Recordings are organized by date with separate files for each source.

## Build Commands

```bash
# Build main app (uses workspace for proper dependency resolution)
xcodebuild build -scheme ISORecorder -workspace ISORecorder.xcworkspace

# Run all tests
xcodebuild test -scheme ISORecorder -workspace ISORecorder.xcworkspace -destination 'platform=macOS'

# Run a specific test suite
xcodebuild test -scheme ISORecorder -workspace ISORecorder.xcworkspace -destination 'platform=macOS' -only-testing:ISORecorderSharedTests/ConfigurationTests

# Run a single test
xcodebuild test -scheme ISORecorder -workspace ISORecorder.xcworkspace -destination 'platform=macOS' -only-testing:ISORecorderSharedTests/ConfigurationTests/defaultValues

# Format code
swiftformat .
```

Note: The shared package cannot be built/tested standalone via `swift build` due to the Sentry dependency which is only available through the Xcode workspace.

## Architecture

### Module Structure

- **ISORecorder/** - Main macOS app (Xcode project)
- **Packages/ISORecorderShared/** - SPM package containing core business logic, UI components, and configurations

### Key Patterns

- **State Management**: Point-Free's `@Shared` macro (from `swift-sharing`) for persistent configuration stored in `~/.config/ISORecorder/config`
- **Dependency Injection**: Point-Free's `Dependencies` framework
- **Concurrency**: Actor-based frame capture and encoding (`StreamSession` actor)
- **UI**: SwiftUI with `@Observable` pattern

### Recording Pipeline

1. **RecordingManager** - Main actor orchestrating recording sessions, manages frame sources, handles ProPresenter auto start/stop
2. **StreamSession** (Actor) - Handles individual stream capture/encoding for each source
3. **FrameSource** protocol - Abstraction for input sources:
   - `AVDeviceFrameSource` - Cameras/microphones via AVFoundation
   - `NDIFrameSource` - NDI network sources
   - `PreviewFrameSource` - UI previews
4. **WriterSession** - AVAssetWriter wrappers for H.264 video (.mov) and AAC audio (.m4a)

### Key Files

- `Packages/ISORecorderShared/Sources/ISORecorderShared/Recording/RecordingManager.swift` - Core orchestration
- `Packages/ISORecorderShared/Sources/ISORecorderShared/Recording/RecordingSession.swift` - Recording pipeline
- `Packages/ISORecorderShared/Sources/ISORecorderShared/Configuration/Configuration.swift` - Persistent state model
- `ISORecorder/ISORecorderApp.swift` - App entry point

## Code Style

- Uses SwiftFormat with tab indentation (see `.swiftformat`)
- Swift 6.2 with upcoming features enabled (MemberImportVisibility, InferIsolatedConformances, NonisolatedNonsendingByDefault, ImmutableWeakCaptures)
- Target: macOS 15+

## Dependencies

- **swift-ndi** - NDI SDK wrapper (requires NDI SDK installed at `/Library/NDI SDK for Apple/`)
- **swift-propresenter** - ProPresenter client library
- **swift-sharing** - Shared state management
- **SFSafeSymbols** - Type-safe SF Symbols
- **Sentry** - Error tracking (main app only)

## Logging

Use the global `log` singleton (LogHandler) instead of print/NSLog. Logs go to OSLog, Sentry breadcrumbs, and `~/.config/ISORecorder/logs/`.

## Testing

Tests use Swift Testing framework with Point-Free's dependency injection:

```swift
@MainActor
@Suite("MyTests")
struct MyTests {
    @Shared(.configuration) var configuration

    init() {
        // Set up test configuration
        $configuration.withLock { $0.recordingDirectory = URL.temporaryDirectory }
    }

    @Test
    func myTest() {
        withDependencies {
            $0.frameSource = FrameSourceFactory { _ in PreviewFrameSource(...) }
            $0.proPresenter = ProPresenterDependency(client: { mock.asClient() })
        } operation: {
            // Test code with mocked dependencies
        }
    }
}
```

For testing observation changes, use `RunLoop.main.run(until: Date())` to yield to the run loop after mutating `@Observable` mock properties.

Always use `@Dependencies` for thinks like timers (`\.continuousClock`) and the current time (`\.date`).

Do not use `Task.sleep` or any other real time timers. You can use `Task.megaYield()` to wait for a task to start running.

## Experimenting

You can build and run the app and then start and stop recording using `PUT http://localhost:8765/recording/start` and `PUT http://localhost:8765/recording/stop`.

By default recordings are saved to ~/Movies/Recordings. Then you can use `ffprobe` to examine the output.
