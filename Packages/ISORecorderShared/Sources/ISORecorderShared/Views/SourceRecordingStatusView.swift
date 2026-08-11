import SwiftUI

enum SourceRecordingStatus: Equatable {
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

	init(
		isRecording: Bool,
		isSourceAvailable: Bool,
		expectsAudio: Bool,
		expectsVideo: Bool,
		info: StreamSessionInfo?,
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

	var isVisible: Bool {
		presentation != nil
	}

	fileprivate var presentation: Presentation? {
		switch self {
		case .idle, .recording:
			return nil
		case .waiting:
			return Presentation(
				message: "Waiting for source…",
				systemImage: "clock",
				severity: .neutral,
			)
		case .droppedVideoFrames:
			return Presentation(
				message: "Some video frames weren’t recorded",
				systemImage: "exclamationmark.triangle.fill",
				severity: .warning,
			)
		case .droppedAudio:
			return Presentation(
				message: "Some audio wasn’t recorded",
				systemImage: "exclamationmark.triangle.fill",
				severity: .warning,
			)
		case .droppedAudioAndVideo:
			return Presentation(
				message: "Some audio and video weren’t recorded",
				systemImage: "exclamationmark.triangle.fill",
				severity: .warning,
			)
		case .recordingInterrupted:
			return Presentation(
				message: "Recording was briefly interrupted",
				systemImage: "exclamationmark.triangle.fill",
				severity: .warning,
			)
		case .recordingWithoutAudio:
			return Presentation(
				message: "Recording without audio",
				systemImage: "exclamationmark.triangle.fill",
				severity: .warning,
			)
		case .recordingWithoutVideo:
			return Presentation(
				message: "Recording without video",
				systemImage: "exclamationmark.triangle.fill",
				severity: .warning,
			)
		case .unavailable:
			return Presentation(
				message: "Source unavailable",
				systemImage: "exclamationmark.octagon.fill",
				severity: .error,
			)
		case .notRecording:
			return Presentation(
				message: "Source isn’t recording",
				systemImage: "exclamationmark.octagon.fill",
				severity: .error,
			)
		}
	}

	func accessibilityAnnouncement(sourceName: String) -> String? {
		guard let presentation, presentation.severity != .neutral else { return nil }
		return "\(sourceName) recording status: \(presentation.message)"
	}

	fileprivate struct Presentation {
		var message: String
		var systemImage: String
		var severity: Severity
	}

	fileprivate enum Severity: Equatable {
		case neutral
		case warning
		case error

		var color: Color {
			switch self {
			case .neutral:
				Color(nsColor: .secondaryLabelColor)
			case .warning:
				Color(nsColor: .systemYellow)
			case .error:
				Color(nsColor: .systemRed)
			}
		}

		var textColor: Color {
			switch self {
			case .neutral:
				Color(nsColor: .secondaryLabelColor)
			case .warning, .error:
				Color(nsColor: .labelColor)
			}
		}
	}
}

struct SourceRecordingStatusView: View {
	var status: SourceRecordingStatus
	var sourceName: String?

	init(status: SourceRecordingStatus, sourceName: String? = nil) {
		self.status = status
		self.sourceName = sourceName
	}

	var body: some View {
		if let presentation = status.presentation {
			HStack(spacing: 6) {
				Image(systemName: presentation.systemImage)
					.foregroundStyle(presentation.severity.color)
					.symbolRenderingMode(.monochrome)
					.accessibilityHidden(true)

				Text(presentation.message)
					.foregroundStyle(presentation.severity.textColor)
			}
			.font(.callout)
			.fixedSize(horizontal: false, vertical: true)
			.accessibilityLabel(accessibilityLabel(for: presentation.message))
		}
	}

	private func accessibilityLabel(for message: String) -> String {
		if let sourceName {
			return "\(sourceName) recording status: \(message)"
		}
		return "Recording status: \(message)"
	}
}
