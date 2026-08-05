import CoreMedia
import Dependencies
import NDI
import Sharing
import SwiftUI

private let previewWidth: CGFloat = 300

struct SourcesView: View {
	var sources: [SourceManager]

	var body: some View {
		ScrollView {
			LazyVGrid(
				columns: [
					GridItem(.adaptive(minimum: 350, maximum: 800), spacing: 20, alignment: .top),
				],
				spacing: 20,
			) {
				ForEach(sources) { source in
					SourceView(source: source)
				}
			}
		}
	}
}

struct SourceView: View {
	@Feature(.videoPreviews) var videoPreviewsEnabled: Bool
	@Feature(.audioMeters) var audioMetersEnabled: Bool

	var source: SourceManager

	@State private var duration: Duration?
	@State private var videoResolution: CGSize?

	var body: some View {
		VStack(alignment: .leading) {
			VStack(alignment: .leading) {
				Text(source.name)
					.font(.headline)

				RecorderInfoView(duration: duration)
					.task(id: source.recorder.map { ObjectIdentifier($0) }) {
						guard let recorder = source.recorder else {
							self.duration = nil
							return
						}
						for await info in recorder.infoPublisher {
							self.duration = info.duration
						}
					}
			}
			.padding(.horizontal)
			.padding(.top)

			if source.frameSource.hasVideo {
				ZStack {
					Rectangle()

					if videoPreviewsEnabled {
						AVSampleBufferView(
							frameSource: source.frameSource,
							resolution: $videoResolution,
						)
					}
				}
				.aspectRatio(videoResolution ?? CGSize(width: 16, height: 9), contentMode: .fit)
			}

			if source.frameSource.hasAudio {
				if audioMetersEnabled {
					MultiChannelMetersView(source: source.frameSource)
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
