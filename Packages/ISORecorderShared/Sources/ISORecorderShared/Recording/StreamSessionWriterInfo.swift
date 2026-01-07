import CoreMedia
import Foundation
import Observation
import Synchronization

final class StreamSessionInfo: Observable, Sendable {
	// MARK: - Observation

	private let _$observationRegistrar = Observation.ObservationRegistrar()

	nonisolated func access<T>(
		keyPath: KeyPath<StreamSessionInfo, T>
	) {
		_$observationRegistrar.access(self, keyPath: keyPath)
	}

	nonisolated func withMutation<Value, Output>(
		keyPath: KeyPath<StreamSessionInfo, Value>,
		_ mutation: () throws -> Output
	) rethrows -> Output {
		try _$observationRegistrar.withMutation(of: self, keyPath: keyPath, mutation)
	}

	// MARK: - Storage

	private struct Storage {
		var videoInfo: StreamSessionWriterInfo?
		var audioInfo: StreamSessionWriterInfo?
	}

	private let storage = Mutex<Storage>(.init())

	var videoInfo: StreamSessionWriterInfo? {
		get {
			_$observationRegistrar.access(self, keyPath: \.videoInfo)
			return storage.withLock { $0.videoInfo }
		}
		set {
			_$observationRegistrar.withMutation(of: self, keyPath: \.videoInfo) {
				storage.withLock { $0.videoInfo = newValue }
			}
		}
	}

	var audioInfo: StreamSessionWriterInfo? {
		get {
			_$observationRegistrar.access(self, keyPath: \.audioInfo)
			return storage.withLock { $0.audioInfo }
		}
		set {
			_$observationRegistrar.withMutation(of: self, keyPath: \.audioInfo) {
				storage.withLock { $0.audioInfo = newValue }
			}
		}
	}

	nonisolated init() {}

	func startVideo(at presentationTime: CMTime) {
		videoInfo = .init(
			startTime: presentationTime
		)
	}

	func startAudio(at presentationTime: CMTime) {
		audioInfo = .init(
			startTime: presentationTime
		)
	}
}

struct StreamSessionWriterInfo: Sendable {
	let startTime: CMTime
	var lastTime: CMTime?

	var duration: Duration {
		guard let lastTime else { return .zero }

		return .seconds((lastTime - startTime).seconds)
	}

	nonisolated init(startTime: CMTime = .zero) {
		self.startTime = startTime
	}
}
