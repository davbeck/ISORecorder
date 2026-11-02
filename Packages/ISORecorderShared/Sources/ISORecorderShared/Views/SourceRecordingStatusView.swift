import ISORecorderProtocol
import SwiftUI

extension SourceRecordingStatus {
	init(isRecording: Bool, isSourceAvailable: Bool, expectsAudio: Bool, expectsVideo: Bool, info: StreamSessionInfo?) {
		self.init(isRecording: isRecording, isSourceAvailable: isSourceAvailable, expectsAudio: expectsAudio, expectsVideo: expectsVideo, info: info?.remoteHealth)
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
