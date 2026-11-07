import Foundation

public enum SourceRecordingStatus: String, Codable, Equatable, Sendable {
	case idle
	case waiting
	case recording
	case droppedVideoFrames
	case droppedAudio
	case droppedAudioAndVideo
	case recordingInterrupted
	case recordingWithoutAudio
	case recordingWithoutVideo
	case unavailable
	case notRecording

	public init(
		isRecording: Bool,
		isSourceAvailable: Bool,
		expectsAudio: Bool,
		expectsVideo: Bool,
		info: RecordingHealth?,
	) {
		guard isRecording else {
			self = .idle
			return
		}

		guard isSourceAvailable else {
			self = .unavailable
			return
		}

		guard expectsAudio || expectsVideo else {
			self = .notRecording
			return
		}

		guard let info else {
			self = .waiting
			return
		}

		let isAudioRecording = expectsAudio && info.audioState == .recording
		let isVideoRecording = expectsVideo && info.videoState == .recording
		let isRecordingAnything = isAudioRecording || isVideoRecording
		let hasFailedTrack = (expectsAudio && info.audioState == .failed)
			|| (expectsVideo && info.videoState == .failed)

		guard isRecordingAnything else {
			if hasFailedTrack {
				self = .notRecording
			} else if info.hasVideoGaps, info.hasAudioGaps {
				self = .droppedAudioAndVideo
			} else if info.hasVideoGaps {
				self = .droppedVideoFrames
			} else if info.hasAudioGaps {
				self = .droppedAudio
			} else if info.wasInterrupted {
				self = .recordingInterrupted
			} else {
				self = .waiting
			}
			return
		}

		if expectsVideo, info.videoState == .failed {
			self = .recordingWithoutVideo
		} else if expectsAudio, info.audioState == .failed {
			self = .recordingWithoutAudio
		} else if info.hasVideoGaps, info.hasAudioGaps {
			self = .droppedAudioAndVideo
		} else if info.hasVideoGaps {
			self = .droppedVideoFrames
		} else if info.hasAudioGaps {
			self = .droppedAudio
		} else if info.wasInterrupted {
			self = .recordingInterrupted
		} else {
			self = .recording
		}
	}

	public var message: String {
		switch self {
		case .idle: "Idle"
		case .waiting: "Waiting for source…"
		case .recording: "Recording"
		case .droppedVideoFrames: "Some video frames weren’t recorded"
		case .droppedAudio: "Some audio wasn’t recorded"
		case .droppedAudioAndVideo: "Some audio and video weren’t recorded"
		case .recordingInterrupted: "Recording was briefly interrupted"
		case .recordingWithoutAudio: "Recording without audio"
		case .recordingWithoutVideo: "Recording without video"
		case .unavailable: "Source unavailable"
		case .notRecording: "Source isn’t recording"
		}
	}
}
