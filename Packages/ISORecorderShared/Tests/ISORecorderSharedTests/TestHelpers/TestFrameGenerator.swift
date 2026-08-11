import AVFoundation
import CoreMedia
@testable import ISORecorderShared

/// A test video frame that creates a BGRA pixel buffer with a solid color pattern.
/// Uses @unchecked Sendable since CVPixelBuffer is immutable after creation.
struct TestVideoFrame: VideoFrame, @unchecked Sendable {
	let presentationTime: CMTime
	let resolution: CGSize
	let duration: CMTime
	private let pixelBuffer: CVPixelBuffer

	/// Creates a test video frame with a solid color.
	/// - Parameters:
	///   - presentationTime: The presentation timestamp for this frame
	///   - resolution: The video resolution (default: 1920x1080)
	///   - red: Red component (0-255, default: 128)
	///   - green: Green component (0-255, default: 128)
	///   - blue: Blue component (0-255, default: 128)
	init(
		presentationTime: CMTime,
		resolution: CGSize = CGSize(width: 1920, height: 1080),
		duration: CMTime = CMTime(value: 1, timescale: 30),
		pixelFormat: OSType = kCVPixelFormatType_32BGRA,
		red: UInt8 = 128,
		green: UInt8 = 128,
		blue: UInt8 = 128,
	) {
		self.presentationTime = presentationTime
		self.resolution = resolution
		self.duration = duration

		var pixelBuffer: CVPixelBuffer?
		let status = CVPixelBufferCreate(
			kCFAllocatorDefault,
			Int(resolution.width),
			Int(resolution.height),
			pixelFormat,
			[
				kCVPixelBufferCGImageCompatibilityKey: kCFBooleanTrue!,
				kCVPixelBufferCGBitmapContextCompatibilityKey: kCFBooleanTrue!,
			] as CFDictionary,
			&pixelBuffer,
		)

		guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
			fatalError("Failed to create pixel buffer: \(status)")
		}

		CVPixelBufferLockBaseAddress(buffer, [])
		defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

		let baseAddress = CVPixelBufferGetBaseAddress(buffer)!
		let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
		let height = CVPixelBufferGetHeight(buffer)

		switch pixelFormat {
		case kCVPixelFormatType_32BGRA:
			for y in 0 ..< height {
				let rowPtr = baseAddress.advanced(by: y * bytesPerRow)
				let pixels = rowPtr.assumingMemoryBound(to: UInt8.self)
				for x in 0 ..< Int(resolution.width) {
					let offset = x * 4
					pixels[offset + 0] = blue
					pixels[offset + 1] = green
					pixels[offset + 2] = red
					pixels[offset + 3] = 255
				}
			}
		case kCVPixelFormatType_422YpCbCr8:
			precondition(Int(resolution.width).isMultiple(of: 2))
			for y in 0 ..< height {
				let rowPtr = baseAddress.advanced(by: y * bytesPerRow)
				let pixels = rowPtr.assumingMemoryBound(to: UInt8.self)
				for x in stride(from: 0, to: Int(resolution.width), by: 2) {
					let offset = x * 2
					pixels[offset + 0] = 128 // Cb
					pixels[offset + 1] = 128 // Y0
					pixels[offset + 2] = 128 // Cr
					pixels[offset + 3] = 128 // Y1
				}
			}
		default:
			fatalError("Unsupported test pixel format: \(pixelFormat)")
		}

		self.pixelBuffer = buffer
	}

	var sampleBuffer: CMSampleBuffer? {
		var formatDescription: CMFormatDescription?
		CMVideoFormatDescriptionCreateForImageBuffer(
			allocator: kCFAllocatorDefault,
			imageBuffer: pixelBuffer,
			formatDescriptionOut: &formatDescription,
		)

		guard let formatDescription else { return nil }

		var timing = CMSampleTimingInfo(
			duration: duration,
			presentationTimeStamp: presentationTime,
			decodeTimeStamp: .invalid,
		)

		var sampleBuffer: CMSampleBuffer?
		CMSampleBufferCreateReadyWithImageBuffer(
			allocator: kCFAllocatorDefault,
			imageBuffer: pixelBuffer,
			formatDescription: formatDescription,
			sampleTiming: &timing,
			sampleBufferOut: &sampleBuffer,
		)

		return sampleBuffer
	}
}

/// A test audio frame that creates interleaved Float32 PCM audio with a sine wave.
/// Uses @unchecked Sendable since CMBlockBuffer and format descriptions are immutable after creation.
struct TestAudioFrame: AudioFrame, @unchecked Sendable {
	let sampleRate: Int
	let numberOfChannels: Int
	private let blockBuffer: CMBlockBuffer
	private let formatDescription: CMAudioFormatDescription
	private let numSamples: Int
	private let presentationTime: CMTime

	/// Creates a test audio frame with a 440Hz sine wave.
	/// - Parameters:
	///   - presentationTime: The presentation timestamp for this frame
	///   - sampleRate: Audio sample rate (default: 48000)
	///   - numberOfChannels: Number of audio channels (default: 2 for stereo)
	///   - durationMs: Duration of the audio buffer in milliseconds (default: 20ms = 960 samples at 48kHz)
	///   - frequency: Frequency of the sine wave in Hz (default: 440Hz)
	init(
		presentationTime: CMTime,
		sampleRate: Int = 48000,
		numberOfChannels: Int = 2,
		durationMs: Int = 20,
		frequency: Double = 440.0,
	) {
		self.sampleRate = sampleRate
		self.numberOfChannels = numberOfChannels
		self.presentationTime = presentationTime

		let numSamples = (sampleRate * durationMs) / 1000
		self.numSamples = numSamples

		// Create audio data with sine wave
		let bytesPerSample = MemoryLayout<Float32>.size
		let totalBytes = numSamples * numberOfChannels * bytesPerSample

		var audioData = [Float32](repeating: 0, count: numSamples * numberOfChannels)

		for i in 0 ..< numSamples {
			let t = Double(i) / Double(sampleRate)
			let sample = Float32(sin(2.0 * .pi * frequency * t) * 0.5)
			for ch in 0 ..< numberOfChannels {
				audioData[i * numberOfChannels + ch] = sample
			}
		}

		// Create CMBlockBuffer
		var blockBuffer: CMBlockBuffer?
		var status = CMBlockBufferCreateWithMemoryBlock(
			allocator: kCFAllocatorDefault,
			memoryBlock: nil,
			blockLength: totalBytes,
			blockAllocator: kCFAllocatorDefault,
			customBlockSource: nil,
			offsetToData: 0,
			dataLength: totalBytes,
			flags: 0,
			blockBufferOut: &blockBuffer,
		)

		guard status == kCMBlockBufferNoErr, let buffer = blockBuffer else {
			fatalError("Failed to create block buffer: \(status)")
		}

		// Copy audio data into block buffer
		status = CMBlockBufferReplaceDataBytes(
			with: audioData,
			blockBuffer: buffer,
			offsetIntoDestination: 0,
			dataLength: totalBytes,
		)

		guard status == kCMBlockBufferNoErr else {
			fatalError("Failed to copy audio data: \(status)")
		}

		self.blockBuffer = buffer

		// Create audio format description (interleaved Float32)
		var asbd = AudioStreamBasicDescription(
			mSampleRate: Float64(sampleRate),
			mFormatID: kAudioFormatLinearPCM,
			mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
			mBytesPerPacket: UInt32(bytesPerSample * numberOfChannels),
			mFramesPerPacket: 1,
			mBytesPerFrame: UInt32(bytesPerSample * numberOfChannels),
			mChannelsPerFrame: UInt32(numberOfChannels),
			mBitsPerChannel: UInt32(bytesPerSample * 8),
			mReserved: 0,
		)

		var formatDescription: CMAudioFormatDescription?
		status = CMAudioFormatDescriptionCreate(
			allocator: kCFAllocatorDefault,
			asbd: &asbd,
			layoutSize: 0,
			layout: nil,
			magicCookieSize: 0,
			magicCookie: nil,
			extensions: nil,
			formatDescriptionOut: &formatDescription,
		)

		guard status == noErr, let format = formatDescription else {
			fatalError("Failed to create audio format description: \(status)")
		}

		self.formatDescription = format
	}

	var sampleBuffer: CMSampleBuffer? {
		var sampleBuffer: CMSampleBuffer?

		var timing = CMSampleTimingInfo(
			duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
			presentationTimeStamp: presentationTime,
			decodeTimeStamp: .invalid,
		)

		let status = CMSampleBufferCreate(
			allocator: kCFAllocatorDefault,
			dataBuffer: blockBuffer,
			dataReady: true,
			makeDataReadyCallback: nil,
			refcon: nil,
			formatDescription: formatDescription,
			sampleCount: numSamples,
			sampleTimingEntryCount: 1,
			sampleTimingArray: &timing,
			sampleSizeEntryCount: 0,
			sampleSizeArray: nil,
			sampleBufferOut: &sampleBuffer,
		)

		guard status == noErr else {
			return nil
		}

		return sampleBuffer
	}
}
