import Dependencies
import Foundation
@testable import ISORecorderShared
import Sharing
import Testing

@MainActor
@Suite("RecordingManager")
struct RecordingManagerTests {
	@Shared(.configuration) var configuration

	init() {
		self.$configuration.withLock {
			$0.recordingDirectory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		}
	}

	@Test
	func sourcesReturnsConfiguredSources() async {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
				.ndi("Camera 2", customName: "Main Stage"),
			]
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				PreviewFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()

			let sources = manager.sources

			#expect(sources.count == 2)
			#expect(sources[0].id == configuration.sources[0].id)
			#expect(sources[1].id == configuration.sources[1].id)
			#expect(sources[0].connectionType == .ndi(name: "Camera 1"))
			#expect(sources[1].connectionType == .ndi(name: "Camera 2"))
			#expect(sources[1].name == "Main Stage")
		}
	}

	@Test
	func sourcesFiltersOutInvalidFrameSources() {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
				.ndi("Camera 2"),
			]
		}

		withDependencies {
			// Only create frame source for Camera 1
			$0.frameSource = FrameSourceFactory { source in
				if case .ndi(name: "Camera 1") = source.connectionType {
					return PreviewFrameSource(id: source.connectionType)
				}
				return nil
			}
		} operation: {
			let manager = RecordingManager()

			let sources = manager.sources

			#expect(sources.count == 1)
			#expect(sources[0].connectionType == .ndi(name: "Camera 1"))
		}
	}

	@Test
	func sourcesReusesExistingFrameSources() {
		$configuration.withLock {
			$0.sources = [
				.ndi("Camera 1"),
			]
		}

		let createCount = LockIsolated(0)
		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				createCount.withValue { $0 += 1 }
				return PreviewFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()

			// Access sources multiple times
			_ = manager.sources
			_ = manager.sources
			_ = manager.sources

			// Should only create one frame source
			#expect(createCount.value == 1)
		}
	}

	@Test
	func sourcesReturnsEmptyWhenNoSourcesConfigured() {
		$configuration.withLock {
			$0.sources = []
		}

		withDependencies {
			$0.frameSource = FrameSourceFactory { source in
				PreviewFrameSource(id: source.connectionType)
			}
		} operation: {
			let manager = RecordingManager()

			let sources = manager.sources

			#expect(sources.isEmpty)
		}
	}
}
