import Algorithms
import CoreMedia
import Foundation
import ISORecorderProtocol
import Observation
import Synchronization

struct StreamSessionInfo {
	// MARK: - Storage

	var videoAspectRatio: Double?
	var videoInfo: StreamSessionWriterInfo?
	var audioInfo: StreamSessionWriterInfo?
	var videoState = RecordingTrackState.waiting
	var audioState = RecordingTrackState.waiting
	var hasVideoGaps = false
	var hasAudioGaps = false
	var wasInterrupted = false
	var droppedVideoFrameCount = 0
	var droppedAudioFrameCount = 0
	var finalizationFailureCount = 0

	init() {}

	mutating func startVideo(at presentationTime: CMTime) {
		videoInfo = .init(
			startTime: presentationTime,
		)
	}

	mutating func updateVideo(at presentationTime: CMTime) {
		videoInfo?.lastTime = presentationTime
		videoState = .recording
	}

	mutating func startAudio(at presentationTime: CMTime) {
		audioInfo = .init(
			startTime: presentationTime,
		)
	}

	mutating func updateAudio(at presentationTime: CMTime) {
		audioInfo?.lastTime = presentationTime
		audioState = .recording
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

extension StreamSessionInfo {
	var remoteHealth: RecordingHealth {
		var health = RecordingHealth()
		health.audioState = audioState
		health.videoState = videoState
		health.hasAudioGaps = hasAudioGaps
		health.hasVideoGaps = hasVideoGaps
		health.wasInterrupted = wasInterrupted
		health.droppedAudioFrameCount = droppedAudioFrameCount
		health.droppedVideoFrameCount = droppedVideoFrameCount
		health.finalizationFailureCount = finalizationFailureCount
		return health
	}
}
