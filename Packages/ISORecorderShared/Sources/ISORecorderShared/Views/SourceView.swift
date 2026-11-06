import Accessibility
import CoreMedia
import Dependencies
import ISORecorderProtocol
import NDI
import Sharing
import SwiftUI

private let previewWidth: CGFloat = 300

struct SourcesView: View {
	var sources: [SourceManager]
	var isRecording: Bool

	var body: some View {
		GeometryReader { geometry in
			let columnCount = max(1, min(sources.count, Int((geometry.size.width + 20) / (350 + 20))))

			ScrollView {
				LazyVGrid(
					columns: Array(
						repeating: GridItem(.flexible(minimum: 0, maximum: 1500), spacing: 20, alignment: .top),
						count: columnCount,
					),
					spacing: 20,
				) {
					ForEach(sources) { source in
						SourceView(source: source, isRecording: isRecording)
					}
				}
			}
		}
	}
}

struct SourceView: View {
	@Feature(.videoPreviews) var videoPreviewsEnabled: Bool
	@Feature(.audioMeters) var audioMetersEnabled: Bool

	var source: SourceManager
	var isRecording: Bool

	@State private var info: StreamSessionInfo?
	@State private var videoResolution: CGSize?

	private var recordingStatus: SourceRecordingStatus {
		SourceRecordingStatus(
			isRecording: isRecording,
			isSourceAvailable: source.frameSource != nil,
			expectsAudio: source.frameSource?.hasAudio ?? source.connectionType.hasAudio,
			expectsVideo: source.frameSource?.hasVideo ?? source.connectionType.hasVideo,
			info: info,
		)
	}

	var body: some View {
		VStack(alignment: .leading) {
			VStack(alignment: .leading, spacing: 8) {
				Text(source.name)
					.font(.headline)

				RecorderInfoView(duration: info?.duration)
					.task(id: source.recorder.map { ObjectIdentifier($0) }) {
						guard let recorder = source.recorder else {
							self.info = nil
							return
						}
						for await info in recorder.infoPublisher {
							self.info = info
						}
					}

				if recordingStatus.isVisible {
					SourceRecordingStatusView(status: recordingStatus, sourceName: source.name)
				}
			}
			.padding(.horizontal)
			.padding(.top)

			if let frameSource = source.frameSource, frameSource.hasVideo {
				ZStack {
					Rectangle()

					if videoPreviewsEnabled {
						AVSampleBufferView(
							frameSource: frameSource,
							resolution: $videoResolution,
						)
					}
				}
				.aspectRatio(videoResolution ?? CGSize(width: 16, height: 9), contentMode: .fit)
			} else if source.frameSource == nil, source.connectionType.hasVideo {
				UnavailableVideoPreview()
			}

			if let frameSource = source.frameSource, frameSource.hasAudio {
				if audioMetersEnabled {
					MultiChannelMetersView(source: frameSource)
				} else {
					VStack(spacing: 2) {
						Rectangle()
							.fill(.green)
							.frame(height: 10)
						Rectangle()
							.fill(.green)
							.frame(height: 10)
					}
				}
			} else if source.frameSource == nil, source.connectionType.hasAudio {
				UnavailableAudioMetersView()
			}
		}
		.monospacedDigit()
		.onChange(of: recordingStatus) { _, status in
			guard let announcement = status.accessibilityAnnouncement(sourceName: source.name) else { return }
			AccessibilityNotification.Announcement(announcement).post()
		}
	}
}

private struct UnavailableVideoPreview: View {
	var body: some View {
		ZStack {
			Rectangle()
				.fill(.black)

			Image(systemName: "video.slash")
				.font(.title2)
				.foregroundStyle(.secondary)
		}
		.aspectRatio(CGSize(width: 16, height: 9), contentMode: .fit)
		.accessibilityHidden(true)
	}
}

private struct UnavailableAudioMetersView: View {
	var body: some View {
		ZStack {
			VStack(spacing: 2) {
				Rectangle()
					.fill(.quaternary)
					.frame(height: 10)
				Rectangle()
					.fill(.quaternary)
					.frame(height: 10)
			}

			Image(systemName: "mic.slash")
				.foregroundStyle(.secondary)
		}
		.accessibilityHidden(true)
	}
}

struct RecorderInfoView: View {
	var duration: Duration?

	var body: some View {
		Text((duration ?? .zero).formatted(Duration.TimeFormatStyle(pattern: .hourMinuteSecond)))
			.font(.largeTitle)
			.foregroundStyle(duration == nil ? .tertiary : .primary)
	}
}

// #Preview {
//	SourcesView(sources: [
//		(
//			source: PreviewFrameSource(
//				sourceName: "MEVO-KH4KR"
//			),
//			recorder: nil
//		),
//		(
//			source: PreviewFrameSource(
//				sourceName: "Blackmagic Streaming Encoder 4K"
//			),
//			recorder: nil
//		),
//		(
//			source: PreviewFrameSource(
//				sourceName: "Blackmagic Streaming Encoder 4K"
//			),
//			recorder: nil
//		),
//	])
//	.frame(width: 1024, height: 425)
// }

// #Preview("Video only") {
//	SourceView(
//		source: PreviewFrameSource(
//			sourceName: "Facetime HD",
//			hasAudio: false
//		),
//		recorder: nil
//	)
//	.padding()
// }
//
// #Preview("Audio only") {
//	SourceView(
//		source: PreviewFrameSource(
//			sourceName: "Internal mic",
//			hasVideo: false
//		),
//		recorder: nil
//	)
//	.padding()
// }
