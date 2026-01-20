import AVFoundation
import SwiftUI

struct VideoCodecPicker: View {
	@Binding var codec: VideoEncodingConfig.Codec

	var body: some View {
		Picker("Codec", selection: $codec) {
			Text("H.264 (Most Compatible)")
				.tag(VideoEncodingConfig.Codec.h264)

			Text("HEVC (Smaller Sizes)")
				.tag(VideoEncodingConfig.Codec.hevc)
			Text("HEVC with Alpha")
				.tag(VideoEncodingConfig.Codec.hevcWithAlpha)

			Text("Apple ProRes 4444 XQ")
				.tag(VideoEncodingConfig.Codec.appleProRes4444XQ)
			Text("Apple ProRes 4444")
				.tag(VideoEncodingConfig.Codec.proRes4444)
			Text("Apple ProRes 422 HQ")
				.tag(VideoEncodingConfig.Codec.proRes422HQ)
			Text("Apple ProRes 422")
				.tag(VideoEncodingConfig.Codec.proRes422)
			Text("Apple ProRes 422 LT")
				.tag(VideoEncodingConfig.Codec.proRes422LT)
			Text("Apple ProRes 422 Proxy")
				.tag(VideoEncodingConfig.Codec.proRes422Proxy)
		}
	}
}

#Preview {
	@Previewable @State var codec: VideoEncodingConfig.Codec = .h264

	VideoCodecPicker(codec: $codec)
		.padding()
}
