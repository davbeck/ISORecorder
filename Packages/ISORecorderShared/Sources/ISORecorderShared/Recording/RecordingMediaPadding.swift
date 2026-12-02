import AudioToolbox
import CoreMedia
import Foundation

enum MediaPaddingError: Error {
	case coreMedia(operation: String, status: OSStatus)
	case unsupportedAudioFormat
}

extension CMSampleBuffer {
	func audioSamples(startingAt start: CMTime? = nil, endingAt end: CMTime? = nil) throws -> CMSampleBuffer? {
		let firstTime = presentationTimeStamp
		let lastTime = firstTime + duration
		let start = max(start ?? firstTime, firstTime)
		let end = min(end ?? lastTime, lastTime)
		guard start < end else { return nil }
		guard start > firstTime || end < lastTime else { return self }
		guard let formatDescription,
		      let description = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription),
		      description.pointee.mFormatID == kAudioFormatLinearPCM
		else { throw MediaPaddingError.unsupportedAudioFormat }
		let sampleRate = CMTimeScale(description.pointee.mSampleRate)
		func offset(_ time: CMTime) -> Int {
			let samples = CMTimeConvertScale(time - presentationTimeStamp, timescale: sampleRate, method: .roundHalfAwayFromZero)
			return min(numSamples, max(0, Int(samples.value)))
		}
		let skip = start == firstTime ? 0 : offset(start)
		let count = (end == lastTime ? numSamples : offset(end)) - skip
		guard count > 0 else { return nil }
		guard count < numSamples else { return self }
		var timing = CMSampleTimingInfo(
			duration: CMTime(value: 1, timescale: sampleRate),
			presentationTimeStamp: firstTime + CMTime(value: Int64(skip), timescale: sampleRate),
			decodeTimeStamp: .invalid,
		)
		var copy: CMSampleBuffer?
		let status = CMSampleBufferCreateReady(
			allocator: kCFAllocatorDefault, dataBuffer: nil, formatDescription: formatDescription,
			sampleCount: count, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
			sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &copy,
		)
		guard status == noErr, let copy else {
			throw MediaPaddingError.coreMedia(operation: "Creating trimmed audio", status: status)
		}
		// Multichannel NDI audio can omit the channel layout required by AVAudioFormat.
		try withAudioBufferList { buffers, _ in
			let bytesPerFrame = Int(description.pointee.mBytesPerFrame)
			for index in buffers.indices {
				buffers[index].mData = buffers[index].mData?.advanced(by: skip * bytesPerFrame)
				buffers[index].mDataByteSize = UInt32(count * bytesPerFrame)
			}
			try copy.setDataBuffer(fromAudioBufferList: buffers.unsafePointer)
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
