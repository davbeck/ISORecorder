import Dependencies
import NDI
import Sharing
import SwiftUI

private let previewWidth: CGFloat = 300

struct SourceView: View {
	var source: any FrameSource
	var recorder: StreamSession?

	var body: some View {
		VStack(alignment: .leading) {
			Text(source.name)
				.font(.headline)

			if source.hasVideo {
				HStack(alignment: .top) {
					Rectangle()
						.aspectRatio(CGSize(width: 16, height: 9), contentMode: .fit)
						.frame(width: previewWidth)

//					if let info = recorder?.info.videoInfo {
//						RecorderInfoView(info: info)
//					} else {
						Spacer()
//					}
				}
			}

			if source.hasAudio {
				HStack(alignment: .top) {
					VStack(spacing: 2) {
						Rectangle()
							.fill(.green)
							.frame(height: 10)
						Rectangle()
							.fill(.green)
							.frame(height: 10)
					}
					.frame(width: previewWidth)

//					if let info = recorder?.info.audioInfo {
//						RecorderInfoView(info: info)
//					} else {
						Spacer()
//					}
				}
			}
		}
		.monospacedDigit()
	}
}

//struct RecorderInfoView: View {
//	var info: StreamSessionWriterInfo
//	
//	var body: some View {
//		VStack(alignment: .leading, spacing: 2) {
//			HStack(spacing: 4) {
//				Text(info.outputURL.lastPathComponent)
//					.foregroundStyle(.secondary)
//
//				Spacer()
//
//				Text(info.duration.formatted(Duration.TimeFormatStyle(pattern: .minuteSecond)))
//					.foregroundStyle(.secondary)
//			}
//		}
//	}
//}

#Preview {
	SourceView(
		source: PreviewFrameSource(
			name: "NDI Camera"
		),
		recorder: nil
	)
	.padding()
	.frame(width: 1024)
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
