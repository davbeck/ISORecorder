import SwiftUI

struct VideoCodecQualityPicker: View {
	@Binding var quality: VideoEncodingConfig.Quality

	var losslessAvailable: Bool

	var body: some View {
		Picker("Encoding Quality", selection: $quality) {
			Section("Constant") {
				Text("Low")
					.tag(VideoEncodingConfig.Quality.constantLow)
				Text("Medium")
					.tag(VideoEncodingConfig.Quality.constantMedium)
				Text("High")
					.tag(VideoEncodingConfig.Quality.constantHigh)

				if losslessAvailable {
					Text("Lossless")
						.tag(VideoEncodingConfig.Quality.lossless)
				}
			}

			Section("Average Bitrate") {
				Text("8 Mbps")
					.tag(VideoEncodingConfig.Quality.average(bitrate: 8_000_000))
				Text("15 Mbps")
					.tag(VideoEncodingConfig.Quality.average(bitrate: 15_000_000))
				Text("30 Mbps")
					.tag(VideoEncodingConfig.Quality.average(bitrate: 30_000_000))
			}
		}
	}
}

#Preview {
	@Previewable @State var quality: VideoEncodingConfig.Quality = .default

	VideoCodecQualityPicker(quality: $quality, losslessAvailable: true)
		.padding()
}
