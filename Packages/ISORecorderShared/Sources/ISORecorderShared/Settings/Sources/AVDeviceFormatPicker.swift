import AVFoundation
import SwiftUI

struct AVDeviceFormatPicker: View {
	@Binding var config: AVDeviceFormatConfig
	var device: AVCaptureDevice?

	var body: some View {
		Picker("Quality", selection: $config.mode) {
			Text("Highest Quality")
				.tag(AVDeviceFormatConfig.Mode.highest)

			if let device {
				Divider()

				ForEach(formatOptions(from: device.formats)) { option in
					Text(option.label)
						.tag(option.id)
				}
			}
		}
	}

	private struct FormatOption: Identifiable {
		var id: AVDeviceFormatConfig.Mode
		var label: String
	}

	/// Returns options with immutable, unique IDs, sorted by quality (highest first).
	private func formatOptions(from formats: [AVCaptureDevice.Format]) -> [FormatOption] {
		var seen = Set<AVDeviceFormatConfig.Mode>()
		var result: [FormatOption] = []

		for format in formats {
			let dims = format.formatDescription.dimensions
			let frameRateRanges = format.videoSupportedFrameRateRanges.map {
				$0.minFrameRate ... $0.maxFrameRate
			}
			for frameRate in supportedFrameRateOptions(from: frameRateRanges) {
				let mode = AVDeviceFormatConfig.Mode.specific(
					width: Int(dims.width),
					height: Int(dims.height),
					frameRate: frameRate,
				)
				guard seen.insert(mode).inserted else { continue }
				result.append(FormatOption(
					id: mode,
					label: formatLabel(dimensions: dims, frameRate: frameRate),
				))
			}
		}

		return result.sorted { lhs, rhs in
			guard
				case let .specific(lhsWidth, lhsHeight, lhsFrameRate) = lhs.id,
				case let .specific(rhsWidth, rhsHeight, rhsFrameRate) = rhs.id
			else { return false }

			let lhsPixels = lhsWidth * lhsHeight
			let rhsPixels = rhsWidth * rhsHeight
			if lhsPixels != rhsPixels {
				return lhsPixels > rhsPixels
			}
			return lhsFrameRate > rhsFrameRate
		}
	}

	private func formatLabel(dimensions: CMVideoDimensions, frameRate: Double) -> String {
		// Use common resolution names when applicable
		let resolutionName: String
		switch (Int(dimensions.width), Int(dimensions.height)) {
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
			resolutionName = "\(dimensions.width)×\(dimensions.height)"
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
