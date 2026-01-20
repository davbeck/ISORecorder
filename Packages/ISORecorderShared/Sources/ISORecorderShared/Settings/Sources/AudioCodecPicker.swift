import CoreAudioTypes
import SwiftUI

struct AudioCodecPicker: View {
	@Binding var format: AudioEncodingConfig.Format

	var body: some View {
		Picker("Format", selection: $format) {
			Text("AAC")
				.tag(AudioEncodingConfig.Format.aac(bitrate: 128_000))

			Text("PCM")
				.tag(AudioEncodingConfig.Format.pcm)
		}
	}
}

#Preview {
	@Previewable @State var format: AudioEncodingConfig.Format = .default

	AudioCodecPicker(format: $format)
		.padding()
}
