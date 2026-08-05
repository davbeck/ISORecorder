# ISORecorder

ISORecorder is a macOS SwiftUI app that records independent NDI, camera, and microphone sources, with optional ProPresenter automation.

## Repository layout

- `ISORecorder/` contains the thin app target and macOS integration.
- `Packages/ISORecorderShared/Sources/ISORecorderShared/` contains the recording, configuration, dependency, and UI implementation.
- `Packages/ISORecorderShared/Tests/ISORecorderSharedTests/` contains the main Swift Testing suites.

Keep reusable behavior in `ISORecorderShared`. Treat `Package.swift`, the Xcode project, and `.swiftformat` as authoritative for versions, dependencies, and formatting.

## Commands

Use the workspace for builds and tests:

```bash
xcodebuild build -workspace ISORecorder.xcworkspace -scheme ISORecorder
xcodebuild test -workspace ISORecorder.xcworkspace -scheme ISORecorder -destination 'platform=macOS'
bin/format
```

While iterating, narrow tests with `-only-testing:ISORecorderSharedTests/SuiteName` and run the full workspace suite for cross-cutting changes. NDI builds expect the SDK at `/Library/NDI SDK for Apple/`; media-writing tests require `ffprobe`.

## Conventions

- Follow the existing `@Shared(.configuration)`, Point-Free Dependencies, SwiftUI observation, and actor-isolation patterns.
- Inject clocks and dates with `@Dependency(\.continuousClock)` and `@Dependency(\.date)` in testable code.
- Use the global `log` handler instead of `print` or `NSLog`.
- Preserve backward decoding and add migration coverage when changing persisted configuration.
- Avoid speculative defensive code; keep a workaround only when a reproducing case or test shows it is needed.

## Tests

- Use Swift Testing and dependency-controlled mocks, clocks, and dates.
- Do not use real-time sleeps or `.serialized` to hide flakiness.
- Use `Task.megaYield()` only to let a task begin running.
- After mutating an `@Observable` mock, use `RunLoop.main.run(until: Date())` when observation work must be delivered.
