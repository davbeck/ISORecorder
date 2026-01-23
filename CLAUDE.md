# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

ISORecorder is a macOS application for capturing and recording multiple video/audio sources (NDI feeds, webcams, microphones) with ProPresenter integration for automated capture control. Recordings are organized by date with separate files for each source.

## Build Commands

```bash
# Build main app (Xcode)
xcodebuild build -scheme ISORecorder -project ISORecorder.xcodeproj

# Build shared package only
swift build --package-path Packages/ISORecorderShared

# Run package tests
swift test --package-path Packages/ISORecorderShared

# Format code
swiftformat .
```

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

- `Packages/ISORecorderShared/Sources/ISORecorderShared/RecordingManager.swift` - Core orchestration
- `Packages/ISORecorderShared/Sources/ISORecorderShared/RecordingSession.swift` - Recording pipeline
- `Packages/ISORecorderShared/Sources/ISORecorderShared/Configuration/Configuration.swift` - Persistent state model
- `ISORecorder/ISORecorderApp.swift` - App entry point

## Code Style

- Uses SwiftFormat with tab indentation (see `.swiftformat`)
- Swift 6.2 with upcoming features enabled (MemberImportVisibility, InferIsolatedConformances, NonisolatedNonsendingByDefault, ImmutableWeakCaptures)
- Target: macOS 15+

## Dependencies

- **swift-ndi** - NDI SDK wrapper (local package at `../../../swift-ndi`)
- **swift-propresenter** - ProPresenter client library
- **swift-sharing** - Shared state management
- **SFSafeSymbols** - Type-safe SF Symbols
- **Sentry** - Error tracking (main app only)

## Logging

Use the global `log` singleton (LogHandler) instead of print/NSLog. Logs go to OSLog, Sentry breadcrumbs, and `~/.config/ISORecorder/logs/`.

# Experimenting

You can build and run the app and then start and stop recording using `PUT http://localhost:8765/recording/start` and `PUT http://localhost:8765/recording/stop`.

By default recordings are saved to ~/Movies/Recordings. Then you can use `ffprobe` to examine the output.
