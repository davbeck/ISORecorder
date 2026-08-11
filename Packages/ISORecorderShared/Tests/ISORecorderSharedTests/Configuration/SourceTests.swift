import AVFoundation
import Foundation
import Testing
@testable import ISORecorderShared

@Suite("Source")
struct SourceTests {
	@Test func ndiSourceCreation() {
		let source = Source.ndi("Test Camera")

		#expect(source.connectionType == .ndi(name: "Test Camera"))
		#expect(source.customName == "")
		#expect(source.defaultName == "Test Camera")
		#expect(source.name == "Test Camera")
	}

	@Test func ndiSourceWithCustomName() {
		let source = Source.ndi("NDI-12345", customName: "Main Stage")

		#expect(source.connectionType == .ndi(name: "NDI-12345"))
		#expect(source.customName == "Main Stage")
		#expect(source.name == "Main Stage")
	}

	@Test func sourceRoundTripEncoding() throws {
		let original = Source.ndi("Camera 1", customName: "Stage Left")

		let encoder = JSONEncoder()
		let data = try encoder.encode(original)

		let decoder = JSONDecoder()
		let decoded = try decoder.decode(Source.self, from: data)

		#expect(decoded.id == original.id)
		#expect(decoded.connectionType == original.connectionType)
		#expect(decoded.customName == original.customName)
		#expect(decoded.defaultName == original.defaultName)
	}

	@Test func pairedAVSourceRoundTripEncoding() throws {
		let original = Source(
			connectionType: .videoDevice(id: "video", audioID: "audio"),
			customName: "Capture Card",
			defaultName: "USB Video",
			recordingOutputMode: .combinedAudioVideo,
		)

		let data = try JSONEncoder().encode(original)
		let decoded = try JSONDecoder().decode(Source.self, from: data)

		#expect(decoded == original)
	}

	@Test func updatingAVDevicePairingPreservesSourceIdentity() {
		let id = UUID()
		var source = Source(
			id: id,
			connectionType: .videoDevice(id: "video"),
			defaultName: "Video",
		)

		source.updateAVDevices(videoID: "video", audioID: "audio")

		#expect(source.id == id)
		#expect(source.connectionType == .videoDevice(id: "video", audioID: "audio"))
		#expect(source.recordingOutputMode == .separateFiles)

		source.recordingOutputMode = .combinedAudioVideo
		source.updateAVDevices(videoID: nil, audioID: "audio")

		#expect(source.id == id)
		#expect(source.connectionType == .audioDevice(id: "audio"))
		#expect(source.recordingOutputMode == .separateFiles)
	}

	@Test func sourceWithAVDeviceFormatConfig() throws {
		var source = Source.ndi("Test")
		source.avDeviceFormatConfig = AVDeviceFormatConfig(mode: .specific(width: 1920, height: 1080, frameRate: 30))

		let encoder = JSONEncoder()
		let data = try encoder.encode(source)

		let decoder = JSONDecoder()
		let decoded = try decoder.decode(Source.self, from: data)

		#expect(decoded.avDeviceFormatConfig.mode == .specific(width: 1920, height: 1080, frameRate: 30))
	}

	@Test func avDeviceFormatConfigDefaultsToHighest() {
		let config = AVDeviceFormatConfig()
		#expect(config.mode == .highest)
	}

	@Test func avDeviceFormatConfigRoundTripEncoding() throws {
		let original = AVDeviceFormatConfig(mode: .specific(width: 3840, height: 2160, frameRate: 60))

		let encoder = JSONEncoder()
		let data = try encoder.encode(original)

		let decoder = JSONDecoder()
		let decoded = try decoder.decode(AVDeviceFormatConfig.self, from: data)

		#expect(decoded.mode == original.mode)
	}

	@Test func avDeviceFormatConfigSelectsRequestedFrameRate() {
		let config = AVDeviceFormatConfig(mode: .specific(width: 1920, height: 1080, frameRate: 30))

		#expect(config.selectFrameRate(from: [1 ... 60]) == 30)
	}

	@Test func avDeviceFormatConfigClampsFrameRateToClosestSupportedRange() {
		let config = AVDeviceFormatConfig(mode: .specific(width: 1920, height: 1080, frameRate: 30))

		#expect(config.selectFrameRate(from: [24 ... 24, 60 ... 60]) == 24)
	}

	@Test func frameRateDistanceRecognizesRatesInsideContinuousRange() {
		#expect(frameRateDistance(from: 30, to: [10 ... 60]) == 0)
		#expect(frameRateDistance(from: 30, to: [1 ... 5]) == 25)
	}

	@Test func supportedFrameRateOptionsIncludesStandardRatesInsideContinuousRange() {
		let options = supportedFrameRateOptions(from: [10 ... 60])

		#expect(options.contains(60))
		#expect(options.contains(30))
		#expect(options.contains(25))
		#expect(options.contains(24))
		#expect(!options.contains(120))
	}

	@Test func highestAVDeviceFormatConfigSelectsHighestFrameRate() {
		let config = AVDeviceFormatConfig(mode: .highest)

		#expect(config.selectFrameRate(from: [24 ... 30, 48 ... 60]) == 60)
	}

	@Test func frameDurationUsesExactSupportedBoundary() {
		let supportedDuration = CMTime(value: 1_000_000, timescale: 60_000_240)
		let roundedDuration = CMTime(value: 16_666_600, timescale: 1_000_000_000)

		let selectedDuration = clampedFrameDuration(
			roundedDuration,
			minimum: supportedDuration,
			maximum: supportedDuration,
		)

		#expect(CMTimeCompare(selectedDuration, supportedDuration) == 0)
	}

	@Test func avDeviceFormatConfigSelectsHighestResolution() {
		let config = AVDeviceFormatConfig(mode: .highest)

		// Test with actual device if available
		if let device = AVCaptureDevice.default(for: .video),
		   let selectedFormat = config.selectFormat(from: device.formats)
		{
			// Verify it selected a format
			let dims = selectedFormat.formatDescription.dimensions
			#expect(dims.width > 0)
			#expect(dims.height > 0)

			// Verify it's a landscape format (square formats are not landscape)
			#expect(dims.width > dims.height, "Selected format should be landscape orientation")

			// Verify no other landscape format has higher resolution
			let selectedPixels = Int(dims.width) * Int(dims.height)
			for format in device.formats {
				let otherDims = format.formatDescription.dimensions
				// Only compare against other landscape formats
				if otherDims.width > otherDims.height {
					let otherPixels = Int(otherDims.width) * Int(otherDims.height)
					#expect(selectedPixels >= otherPixels, "Selected format should have highest resolution among landscape formats")
				}
			}
		}
	}
}
