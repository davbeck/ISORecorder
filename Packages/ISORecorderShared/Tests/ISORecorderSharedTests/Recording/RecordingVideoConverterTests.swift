import AVFoundation
import CoreMedia
import CoreVideo
import CustomDump
import Dependencies
import Foundation
import Testing
@testable import ISORecorderShared

@Suite("Recording video conversion", .dependency(\.date, .constant(Date(timeIntervalSince1970: 1000))))
struct RecordingVideoConverterTests {
	@Test
	func preservesLumaChromaMetadataAndSampleTiming() throws {
		let time = CMTime(value: 123_000, timescale: 600)
		let duration = CMTime(value: 1, timescale: 60)
		let sample = try #require(TestVideoFrame(presentationTime: time, resolution: CGSize(width: 10, height: 6), duration: duration, pixelFormat: kCVPixelFormatType_422YpCbCr8).sampleBuffer)
		let image = try #require(sample.imageBuffer)
		CVPixelBufferLockBaseAddress(image, [])
		let base = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
		for y in 0 ..< 6 {
			let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(image))
			for pair in 0 ..< 5 {
				row[pair * 4] = UInt8(40 + pair * 10)
				row[pair * 4 + 1] = UInt8(16 + y * 20 + pair * 2)
				row[pair * 4 + 2] = UInt8(200 - pair * 10)
				row[pair * 4 + 3] = UInt8(17 + y * 20 + pair * 2)
			}
		}
		CVPixelBufferUnlockBaseAddress(image, [])
		CVBufferSetAttachment(image, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
		CVBufferSetAttachment(image, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
		let converter = try RecordingVideoConverter(width: 10, height: 6)
		let converted = try converter.convert(sample)
		let output = try #require(converted.imageBuffer)
		expectNoDifference(CVPixelBufferGetPixelFormatType(output), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
		expectNoDifference(converted.presentationTimeStamp, time)
		expectNoDifference(converted.duration, duration)
		let format = try #require(converted.formatDescription)
		expectNoDifference(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String, kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
		expectNoDifference(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String, kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
		CVPixelBufferLockBaseAddress(output, .readOnly)
		defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
		let luma = CVPixelBufferGetBaseAddressOfPlane(output, 0)!.assumingMemoryBound(to: UInt8.self)
		for y in 0 ..< 6 {
			let row = luma.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(output, 0))
			expectNoDifference(Array(UnsafeBufferPointer(start: row, count: 10)), (0 ..< 10).map { UInt8(16 + y * 20 + $0) })
		}
		let chroma = CVPixelBufferGetBaseAddressOfPlane(output, 1)!.assumingMemoryBound(to: UInt8.self)
		for y in 0 ..< 3 {
			let row = chroma.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(output, 1))
			expectNoDifference(Array(UnsafeBufferPointer(start: row, count: 10)), [40, 200, 50, 190, 60, 180, 70, 170, 80, 160])
		}
	}

	@Test(arguments: [VideoEncodingConfig.Codec.h264, .hevc], [false, true])
	func packedFramesEncodeWithBothWriterLayouts(codec: VideoEncodingConfig.Codec, combined: Bool) async throws {
		let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		defer { try? FileManager.default.removeItem(at: directory) }
		let start = CMTime(value: 30, timescale: 30)
		let size = CGSize(width: 160, height: 90)
		let writer: WriterSession
		let appendVideo: (CMSampleBuffer) async throws -> Void
		if combined {
			let combinedWriter = try CombinedWriterSession(
				startTime: start, name: "Packed", size: size, expectedFrameRate: 30,
				videoEncodingConfig: VideoEncodingConfig(codec: codec), sampleRate: 48000, numberOfChannels: 2,
				audioEncodingConfig: AudioEncodingConfig(), recordingDirectory: directory,
			)
			try await combinedWriter.appendAudio(#require(TestAudioFrame(presentationTime: start, durationMs: 200).sampleBuffer))
			writer = combinedWriter
			appendVideo = combinedWriter.appendVideo
		} else {
			let videoWriter = try VideoWriterSession(startTime: start, name: "Packed", size: size, expectedFrameRate: 30, encodingConfig: VideoEncodingConfig(codec: codec), recordingDirectory: directory)
			writer = videoWriter
			appendVideo = videoWriter.appendVideo
		}
		for index in 0 ..< 6 {
			let frame = TestVideoFrame(presentationTime: CMTime(value: Int64(30 + index), timescale: 30), resolution: size, pixelFormat: kCVPixelFormatType_422YpCbCr8)
			let sample = try #require(frame.sampleBuffer)
			let image = try #require(sample.imageBuffer)
			CVPixelBufferLockBaseAddress(image, [])
			let base = CVPixelBufferGetBaseAddress(image)!.assumingMemoryBound(to: UInt8.self)
			for y in 0 ..< 90 {
				for x in 0 ..< 160 {
					base[y * CVPixelBufferGetBytesPerRow(image) + x * 2 + 1] = UInt8(32 + index * 24)
				}
			}
			CVPixelBufferUnlockBaseAddress(image, [])
			try await appendVideo(sample)
		}
		try await writer.finish(at: CMTime(value: 36, timescale: 30))
		let probe = try await FFprobeValidator().probe(writer.outputURL)
		let video = try #require(probe.streams.first { $0.codecType == "video" })
		expectNoDifference(video.codecName, codec == .h264 ? "h264" : "hevc")
		expectNoDifference(video.width, 160)
		expectNoDifference(video.height, 90)
		#expect(try abs(#require(probe.duration) - 0.2) < 0.05)
		let generator = AVAssetImageGenerator(asset: AVURLAsset(url: writer.outputURL))
		generator.requestedTimeToleranceBefore = .zero
		generator.requestedTimeToleranceAfter = .zero
		let first = try await generator.image(at: .zero)
		let last = try await generator.image(at: CMTime(value: 5, timescale: 30))
		expectNoDifference(first.image.width, 160)
		// Encoders retain earlier pool buffers while later frames are converted.
		// Both ends must retain their own picture, rather than the latest one.
		#expect(try redComponent(last.image) - redComponent(first.image) > 100)
	}

	private func redComponent(_ image: CGImage) throws -> Int {
		var pixel = [UInt8](repeating: 0, count: 4)
		try pixel.withUnsafeMutableBytes { bytes in
			let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
			context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
		}
		return Int(pixel[0])
	}
}
