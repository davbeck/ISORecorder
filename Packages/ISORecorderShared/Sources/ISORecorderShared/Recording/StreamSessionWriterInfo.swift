import Algorithms
import CoreMedia
import Foundation
import Observation
import Synchronization

@MainActor
@Observable
final class StreamSessionInfo {
	// MARK: - Storage

	var videoInfo: StreamSessionWriterInfo?
	var audioInfo: StreamSessionWriterInfo?

	nonisolated init() {}

	func startVideo(at presentationTime: CMTime) {
		videoInfo = .init(
			startTime: presentationTime,
		)
	}

	func updateVideo(at presentationTime: CMTime) {
		videoInfo?.lastTime = presentationTime
	}

	func startAudio(at presentationTime: CMTime) {
		audioInfo = .init(
			startTime: presentationTime,
		)
	}

	func updateAudio(at presentationTime: CMTime) {
		audioInfo?.lastTime = presentationTime
	}

	var duration: Duration? {
		[
			videoInfo?.duration,
			audioInfo?.duration,
		]
		.compacted()
		.min()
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
