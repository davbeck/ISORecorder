import AVFoundation
import SwiftUI

struct AVDeviceFormatPicker: View {
	@Binding var config: AVDeviceFormatConfig
	var device: AVCaptureDevice?

	var body: some View {
		Picker("Format", selection: formatBinding) {
			Text("Highest Quality")
				.tag(AVDeviceFormatConfig.Mode.highest)

			if let device {
				Divider()

				ForEach(uniqueFormats(from: device.formats), id: \.self) { format in
					Text(formatLabel(format))
						.tag(AVDeviceFormatConfig.Mode.specific(
							width: Int(format.formatDescription.dimensions.width),
							height: Int(format.formatDescription.dimensions.height),
							frameRate: format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0,
						))
				}
			}
		}
	}

	private var formatBinding: Binding<AVDeviceFormatConfig.Mode> {
		Binding(
			get: { config.mode },
			set: { config.mode = $0 },
		)
	}

	/// Returns unique formats based on resolution and max frame rate, sorted by quality (highest first)
	private func uniqueFormats(from formats: [AVCaptureDevice.Format]) -> [AVCaptureDevice.Format] {
		var seen = Set<String>()
		var result: [AVCaptureDevice.Format] = []

		// Sort by resolution descending, then by frame rate descending
		let sorted = formats.sorted { a, b in
			let aRes = a.formatDescription.dimensions
			let bRes = b.formatDescription.dimensions
			let aPixels = Int(aRes.width) * Int(aRes.height)
			let bPixels = Int(bRes.width) * Int(bRes.height)

			if aPixels != bPixels {
				return aPixels > bPixels
			}

			let aFrameRate = a.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
			let bFrameRate = b.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
			return aFrameRate > bFrameRate
		}

		for format in sorted {
			let dims = format.formatDescription.dimensions
			let frameRate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
			let key = "\(dims.width)x\(dims.height)@\(Int(frameRate))"

			if !seen.contains(key) {
				seen.insert(key)
				result.append(format)
			}
		}

		return result
	}

	private func formatLabel(_ format: AVCaptureDevice.Format) -> String {
		let dims = format.formatDescription.dimensions
		let frameRate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0

		// Use common resolution names when applicable
		let resolutionName: String
		switch (Int(dims.width), Int(dims.height)) {
		case (3840, 2160):
			resolutionName = "4K UHD"
		case (4096, 2160):
			resolutionName = "4K DCI"
		case (2560, 1440):
			resolutionName = "1440p"
		case (1920, 1080):
			resolutionName = "1080p"
		case (1280, 720):
			resolutionName = "720p"
		case (640, 480):
			resolutionName = "480p"
		default:
			resolutionName = "\(dims.width)×\(dims.height)"
		}

		let frameRateStr = frameRate.truncatingRemainder(dividingBy: 1) == 0
			? "\(Int(frameRate))"
			: String(format: "%.2f", frameRate)

		return "\(resolutionName) @ \(frameRateStr) fps"
	}
}

#Preview {
	@Previewable @State var config = AVDeviceFormatConfig()

	Form {
		AVDeviceFormatPicker(
			config: $config,
			device: AVCaptureDevice.default(for: .video),
		)
	}
	.padding()
	.frame(width: 400)
}
