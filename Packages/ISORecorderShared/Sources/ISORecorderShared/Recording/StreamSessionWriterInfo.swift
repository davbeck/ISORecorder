import Algorithms
import CoreMedia
import Foundation
import Observation
import Synchronization

struct StreamSessionInfo {
	// MARK: - Storage

	var videoInfo: StreamSessionWriterInfo?
	var audioInfo: StreamSessionWriterInfo?

	init() {}

	mutating func startVideo(at presentationTime: CMTime) {
		videoInfo = .init(
			startTime: presentationTime,
		)
	}

	mutating func updateVideo(at presentationTime: CMTime) {
		videoInfo?.lastTime = presentationTime
	}

	mutating func startAudio(at presentationTime: CMTime) {
		audioInfo = .init(
			startTime: presentationTime,
		)
	}

	mutating func updateAudio(at presentationTime: CMTime) {
		audioInfo?.lastTime = presentationTime
	}

	private var maxTime: CMTime {
		max(videoInfo?.lastTime ?? .zero, audioInfo?.lastTime ?? .zero)
	}

	private var minTime: CMTime {
		min(videoInfo?.lastTime ?? .zero, audioInfo?.lastTime ?? .zero)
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
