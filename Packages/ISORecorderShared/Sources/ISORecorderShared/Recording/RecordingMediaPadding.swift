import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation

enum MediaPaddingError: Error {
	case coreMedia(operation: String, status: OSStatus)
	case unsupportedAudioFormat
}

extension CMSampleBuffer {
	func audioSamples(startingAt time: CMTime) throws -> CMSampleBuffer? {
		guard presentationTimeStamp < time else { return self }
		guard let formatDescription,
		      let description = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)
		else { throw MediaPaddingError.unsupportedAudioFormat }
		let skip = Int(CMTimeConvertScale(time - presentationTimeStamp, timescale: CMTimeScale(description.pointee.mSampleRate), method: .roundHalfAwayFromZero).value)
		guard skip > 0 else { return self }
		guard skip < numSamples else { return nil }
		let count = numSamples - skip
		guard let audio = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(cmAudioFormatDescription: formatDescription), frameCapacity: AVAudioFrameCount(count)) else {
			throw MediaPaddingError.unsupportedAudioFormat
		}
		audio.frameLength = AVAudioFrameCount(count)
		var status = CMSampleBufferCopyPCMDataIntoAudioBufferList(self, at: Int32(skip), frameCount: Int32(count), into: audio.mutableAudioBufferList)
		guard status == noErr else {
			throw MediaPaddingError.coreMedia(operation: "Trimming boundary audio", status: status)
		}
		var timing = CMSampleTimingInfo(
			duration: CMTime(value: 1, timescale: CMTimeScale(description.pointee.mSampleRate)),
			presentationTimeStamp: presentationTimeStamp + CMTime(value: Int64(skip), timescale: CMTimeScale(description.pointee.mSampleRate)),
			decodeTimeStamp: .invalid,
		)
		var copy: CMSampleBuffer?
		status = CMSampleBufferCreateReady(
			allocator: kCFAllocatorDefault, dataBuffer: nil, formatDescription: formatDescription,
			sampleCount: count, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
			sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &copy,
		)
		guard status == noErr, let copy else {
			throw MediaPaddingError.coreMedia(operation: "Creating trimmed audio", status: status)
		}
		status = CMSampleBufferSetDataBufferFromAudioBufferList(
			copy, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
			flags: 0, bufferList: audio.audioBufferList,
		)
		guard status == noErr else {
			throw MediaPaddingError.coreMedia(operation: "Copying trimmed audio", status: status)
		}
		return copy
	}

	func retimed(at time: CMTime, sampleDuration: CMTime) throws -> CMSampleBuffer {
		var timing = CMSampleTimingInfo(duration: sampleDuration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
		var copy: CMSampleBuffer?
		let status = CMSampleBufferCreateCopyWithNewTiming(
			allocator: kCFAllocatorDefault,
			sampleBuffer: self,
			sampleTimingEntryCount: 1,
			sampleTimingArray: &timing,
			sampleBufferOut: &copy,
		)
		guard status == noErr, let copy else {
			throw MediaPaddingError.coreMedia(operation: "Retiming media", status: status)
		}
		return copy
	}

	static func silence(format: CMAudioFormatDescription, sampleCount: Int, at time: CMTime) throws -> CMSampleBuffer {
		guard let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
		      description.mFormatID == kAudioFormatLinearPCM
		else { throw MediaPaddingError.unsupportedAudioFormat }

		let planes = description.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? Int(description.mChannelsPerFrame) : 1
		let byteCount = sampleCount * Int(description.mBytesPerFrame) * planes
		var blockBuffer: CMBlockBuffer?
		var status = CMBlockBufferCreateWithMemoryBlock(
			allocator: kCFAllocatorDefault,
			memoryBlock: nil,
			blockLength: byteCount,
			blockAllocator: kCFAllocatorDefault,
			customBlockSource: nil,
			offsetToData: 0,
			dataLength: byteCount,
			flags: 0,
			blockBufferOut: &blockBuffer,
		)
		guard status == noErr, let blockBuffer else {
			throw MediaPaddingError.coreMedia(operation: "Allocating silence", status: status)
		}
		status = CMBlockBufferFillDataBytes(with: 0, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount)
		guard status == noErr else {
			throw MediaPaddingError.coreMedia(operation: "Clearing silence", status: status)
		}

		var timing = CMSampleTimingInfo(
			duration: CMTime(value: 1, timescale: CMTimeScale(description.mSampleRate)),
			presentationTimeStamp: time,
			decodeTimeStamp: .invalid,
		)
		var sampleBuffer: CMSampleBuffer?
		status = CMSampleBufferCreateReady(
			allocator: kCFAllocatorDefault,
			dataBuffer: blockBuffer,
			formatDescription: format,
			sampleCount: sampleCount,
			sampleTimingEntryCount: 1,
			sampleTimingArray: &timing,
			sampleSizeEntryCount: 0,
			sampleSizeArray: nil,
			sampleBufferOut: &sampleBuffer,
		)
		guard status == noErr, let sampleBuffer else {
			throw MediaPaddingError.coreMedia(operation: "Creating silence", status: status)
		}
		return sampleBuffer
	}
}
