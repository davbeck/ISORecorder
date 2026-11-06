import AudioToolbox
import CoreMedia
import Foundation
import Testing
@testable import ISORecorderShared

struct RecordingMediaPaddingTests {
	@Test(arguments: [false, true], [1, 2, 4, 8])
	func trimsPCMWithoutAChannelLayout(interleaved: Bool, channels: Int) throws {
		let source = try audio(interleaved: interleaved, channels: channels)
		let boundary = CMTime(value: 48005, timescale: 48000)
		let trimmed = try #require(try source.audioSamples(startingAt: boundary))
		#expect(trimmed.numSamples == 11)
		#expect(trimmed.presentationTimeStamp == boundary)
		#expect(trimmed.duration == CMTime(value: 11, timescale: 48000))
		#expect(trimmed.formatDescription == source.formatDescription)
		let expected = (0 ..< channels).map { channel in
			(5 ..< 16).map { Float(channel * 100 + $0) }
		}
		#expect(try samples(trimmed, interleaved: interleaved, channels: channels) == expected)
		#expect(try samples(source, interleaved: interleaved, channels: channels) == (0 ..< channels).map { channel in
			(0 ..< 16).map { Float(channel * 100 + $0) }
		})
		// The trimmed sample owns a copy, independent of the source's storage.
		try source.withAudioBufferList { buffers, _ in
			let index = interleaved ? 5 * channels : 5
			buffers[0].mData!.storeBytes(of: Float(-1), toByteOffset: index * MemoryLayout<Float>.size, as: Float.self)
		}
		#expect(try samples(trimmed, interleaved: interleaved, channels: channels) == expected)
	}

	@Test func boundariesKeepOrDiscardWholeBuffers() throws {
		let source = try audio(interleaved: false, channels: 4)
		#expect(try source.audioSamples(startingAt: .zero) === source)
		#expect(try source.audioSamples(startingAt: source.presentationTimeStamp) === source)
		#expect(try source.audioSamples(startingAt: source.presentationTimeStamp + source.duration) == nil)
	}

	private func audio(interleaved: Bool, channels: Int) throws -> CMSampleBuffer {
		// NDI supplies multichannel PCM without a channel layout or a packed flag.
		let bytesPerFrame = UInt32(MemoryLayout<Float>.size * (interleaved ? channels : 1))
		var description = AudioStreamBasicDescription(
			mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
			mFormatFlags: kAudioFormatFlagIsFloat | (interleaved ? 0 : kAudioFormatFlagIsNonInterleaved),
			mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1, mBytesPerFrame: bytesPerFrame,
			mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0,
		)
		var format: CMAudioFormatDescription?
		let status = CMAudioFormatDescriptionCreate(
			allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
			magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format,
		)
		try #require(status == noErr)
		let source = try CMSampleBuffer.silence(format: #require(format), sampleCount: 16, at: CMTime(value: 48000, timescale: 48000))
		try source.withAudioBufferList { buffers, _ in
			for channel in 0 ..< channels {
				for frame in 0 ..< source.numSamples {
					let index = interleaved ? frame * channels + channel : frame
					buffers[interleaved ? 0 : channel].mData!.storeBytes(of: Float(channel * 100 + frame), toByteOffset: index * MemoryLayout<Float>.size, as: Float.self)
				}
			}
		}
		return source
	}

	private func samples(_ sample: CMSampleBuffer, interleaved: Bool, channels: Int) throws -> [[Float]] {
		try sample.withAudioBufferList { buffers, _ in
			(0 ..< channels).map { channel in
				(0 ..< sample.numSamples).map { frame in
					let index = interleaved ? frame * channels + channel : frame
					return buffers[interleaved ? 0 : channel].mData!.loadUnaligned(fromByteOffset: index * MemoryLayout<Float>.size, as: Float.self)
				}
			}
		}
	}
}
