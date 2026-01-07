import Dependencies
import NDI
import Sharing
import SwiftUI

private let previewWidth: CGFloat = 300

struct SourcesView: View {
	var sources: [(source: any FrameSource, recorder: StreamSession?)]

	var body: some View {
		ScrollView {
			LazyVGrid(
				columns: [
					GridItem(.adaptive(minimum: 350, maximum: 800), spacing: 20),
				],
				spacing: 20
			) {
				ForEach(sources, id: \.source.sourceID) { source in
					SourceView(
						source: source.source,
						recorder: source.recorder
					)
				}
			}
		}
	}
}

struct SourceView: View {
	@Feature(.videoPreviews) var videoPreviewsEnabled: Bool
	@Feature(.audioMeters) var audioMetersEnabled: Bool
	@Feature(.recordingDuration) private var recordingDurationEnabled

	var source: any FrameSource
	var recorder: StreamSession?

	var body: some View {
		VStack(alignment: .leading) {
			VStack(alignment: .leading) {
				Text(source.name)
					.font(.headline)

				if recordingDurationEnabled {
					RecorderInfoView(info: recorder?.info.videoInfo)
				}
			}
			.padding(.horizontal)
			.padding(.top)

			if source.hasVideo {
				ZStack {
					Rectangle()

					if videoPreviewsEnabled {
						AVSampleBufferView(frameSource: source)
					}
				}
				.aspectRatio(CGSize(width: 16, height: 9), contentMode: .fit)
			}

			if source.hasAudio {
				if audioMetersEnabled {
					MultiChannelMetersView(source: source)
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
			}
		}
		.monospacedDigit()
	}
}

struct RecorderInfoView: View {
	var info: StreamSessionWriterInfo?

	var duration: Duration {
		info?.duration ?? .zero
	}

	var body: some View {
		Text(duration.formatted(Duration.TimeFormatStyle(pattern: .hourMinuteSecond)))
			.font(.largeTitle)
			.foregroundStyle(info == nil ? .tertiary : .primary)
	}
}

#Preview {
	SourcesView(sources: [
		(
			source: PreviewFrameSource(
				name: "MEVO-KH4KR"
			),
			recorder: nil
		),
		(
			source: PreviewFrameSource(
				name: "Blackmagic Streaming Encoder 4K"
			),
			recorder: nil
		),
		(
			source: PreviewFrameSource(
				name: "Blackmagic Streaming Encoder 4K"
			),
			recorder: nil
		),
	])
	.frame(width: 1024, height: 425)
}

#Preview("Video only") {
	SourceView(
		source: PreviewFrameSource(
			name: "Facetime HD",
			hasAudio: false
		),
		recorder: nil
	)
	.padding()
}

#Preview("Audio only") {
	SourceView(
		source: PreviewFrameSource(
			name: "Internal mic",
			hasVideo: false
		),
		recorder: nil
	)
	.padding()
}
