import Accelerate
import Algorithms
import CoreMedia
import Dependencies
import Foundation
import Observation

@MainActor
@Observable
final class FrameSourceAudioMeter {
	@ObservationIgnored
	@Dependency(\.date) private var date

	let source: any FrameSource

	let peakHoldTimeframe: CMTime

	private var _channelLevelsDB: [[(time: CMTime, level: Float)]] = []

	/// Tracks when we last received a frame, used to detect stale levels when source disconnects
	private var lastUpdateTime: Date?

	/// Returns true if we haven't received frames for longer than the peak hold timeframe
	private var isStale: Bool {
		guard let lastUpdateTime else { return true }
		return date.now.timeIntervalSince(lastUpdateTime) > peakHoldTimeframe.seconds
	}

	// one level per channel
	var channelLevelsDB: [Float?] {
		guard !isStale else {
			return _channelLevelsDB.map { _ in nil }
		}
		return _channelLevelsDB.map { $0.last?.level }
	}

	var peakLevelsDB: [Float?] {
		guard !isStale else {
			return _channelLevelsDB.map { _ in nil }
		}
		return _channelLevelsDB.map {
			$0.map(\.level).max()
		}
	}

	init(
		source: some FrameSource,
		peakHoldTimeframe: CMTime = .init(seconds: 2, preferredTimescale: 1),
	) {
		self.source = source
		self.peakHoldTimeframe = peakHoldTimeframe
	}

	func start() async {
		let frames = await source.frames(bufferingPolicy: .lowLatency)
		for await delivery in frames {
			await process(delivery.frame)
		}
	}

	/// Processes one frame and returns after any meter state update is complete.
	///
	/// Keeping this operation separate from stream iteration makes its completion
	/// semantics explicit and allows callers that already own a frame to await the
	/// corresponding level update.
	func process(_ frame: Frame) async {
		switch frame {
		case .video, .boundary:
			break
		case let .audio(audioFrame):
			guard let sampleBuffer = audioFrame.sampleBuffer else { return }

			async let _levels = computeChannelLevelsDB(from: sampleBuffer)
			let levels = await _levels

			lastUpdateTime = date.now

			for (index, level) in levels.indexed() {
				var history: [(time: CMTime, level: Float)]
				if _channelLevelsDB.indices.contains(index) {
					history = _channelLevelsDB[index]
				} else {
					history = []
					_channelLevelsDB.append([])
				}

				history.append((sampleBuffer.presentationTimeStamp, level))
				if let maxIndex = history.firstIndex(where: { (sampleBuffer.presentationTimeStamp - $0.time) <= peakHoldTimeframe }) {
					history.removeSubrange(0 ..< maxIndex)
				}

				_channelLevelsDB[index] = history
			}
		}
	}
}

private nonisolated func toDBFS(_ rms: Float) -> Float {
	// Avoid -infinity for silent buffers by flooring at a small epsilon
	let epsilon: Float = 1e-7
	let clamped = max(rms, epsilon)
	return Float(20.0 * log10(Double(clamped)))
}

private nonisolated func computeChannelLevelsDB(from sampleBuffer: CMSampleBuffer) -> [Float] {
	guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
	      let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)
	else {
		return []
	}

	let asbd = asbdPtr.pointee
	let numChannels = Int(asbd.mChannelsPerFrame)
	let numFrames = CMSampleBufferGetNumSamples(sampleBuffer)
	guard numChannels > 0, numFrames > 0 else {
		return []
	}

	let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
	let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
	let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
	let bitsPerChannel = Int(asbd.mBitsPerChannel)
	let bytesPerSample = max(1, bitsPerChannel / 8)

	// Prepare AudioBufferList storage sized for either 1 (interleaved) or N (non-interleaved) buffers
	let buffersCount = isNonInterleaved ? numChannels : 1
	let ablSize = MemoryLayout<AudioBufferList>.size + max(0, buffersCount - 1) * MemoryLayout<AudioBuffer>.size
	let ablRaw = UnsafeMutableRawPointer.allocate(byteCount: ablSize, alignment: MemoryLayout<AudioBufferList>.alignment)
	defer { ablRaw.deallocate() }
	let ablPtr = ablRaw.bindMemory(to: AudioBufferList.self, capacity: 1)

	var blockBuffer: CMBlockBuffer?
	let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
		sampleBuffer,
		bufferListSizeNeededOut: nil,
		bufferListOut: ablPtr,
		bufferListSize: ablSize,
		blockBufferAllocator: kCFAllocatorDefault,
		blockBufferMemoryAllocator: kCFAllocatorDefault,
		flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
		blockBufferOut: &blockBuffer,
	)
	guard status == noErr else { return [] }

	let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
	var levelsDB = [Float](repeating: -80.0, count: numChannels)

	if isFloat {
		// Float32 expected
		if isNonInterleaved {
			for ch in 0 ..< numChannels {
				let buf = abl[ch]
				guard let base = buf.mData else { continue }
				let count = Int(buf.mDataByteSize) / bytesPerSample
				guard count >= numFrames else { continue }
				let ptr = base.assumingMemoryBound(to: Float.self)
				var rms: Float = 0
				vDSP_rmsqv(ptr, 1, &rms, vDSP_Length(numFrames))
				levelsDB[ch] = toDBFS(rms)
			}
		} else {
			// Interleaved: one buffer containing all channels
			guard let base = abl[0].mData else { return [] }
			let ptr = base.assumingMemoryBound(to: Float.self)
			for ch in 0 ..< numChannels {
				var rms: Float = 0
				vDSP_rmsqv(ptr + ch, vDSP_Stride(numChannels), &rms, vDSP_Length(numFrames))
				levelsDB[ch] = toDBFS(rms)
			}
		}
	} else if isSignedInt {
		// Handle common signed integer PCM (e.g., 16-bit or 32-bit). Normalize to [-1, 1].
		let scale = Float(pow(2.0, Double(bitsPerChannel - 1))) // e.g., 32768 for 16-bit
		if isNonInterleaved {
			for ch in 0 ..< numChannels {
				let buf = abl[ch]
				guard let base = buf.mData else { continue }
				let sampleCount = Int(buf.mDataByteSize) / bytesPerSample
				guard sampleCount >= numFrames else { continue }

				var sumSq: Double = 0
				if bitsPerChannel == 16 {
					let p = base.assumingMemoryBound(to: Int16.self)
					for i in 0 ..< numFrames {
						let x = Double(p[i]) / Double(scale); sumSq += x * x
					}
				} else if bitsPerChannel == 32 {
					let p = base.assumingMemoryBound(to: Int32.self)
					for i in 0 ..< numFrames {
						let x = Double(p[i]) / Double(scale); sumSq += x * x
					}
				} else {
					continue // unsupported integer width (e.g., 24-bit packed)
				}
				let rms = Float(sqrt(sumSq / Double(numFrames)))
				levelsDB[ch] = toDBFS(rms)
			}
		} else {
			// Interleaved integer PCM
			guard let base = abl[0].mData else { return [] }
			if bitsPerChannel == 16 {
				let p = base.assumingMemoryBound(to: Int16.self)
				for ch in 0 ..< numChannels {
					var sumSq: Double = 0
					var idx = ch
					for _ in 0 ..< numFrames {
						let x = Double(p[idx]) / Double(scale); sumSq += x * x; idx += numChannels
					}
					let rms = Float(sqrt(sumSq / Double(numFrames)))
					levelsDB[ch] = toDBFS(rms)
				}
			} else if bitsPerChannel == 32 {
				let p = base.assumingMemoryBound(to: Int32.self)
				for ch in 0 ..< numChannels {
					var sumSq: Double = 0
					var idx = ch
					for _ in 0 ..< numFrames {
						let x = Double(p[idx]) / Double(scale); sumSq += x * x; idx += numChannels
					}
					let rms = Float(sqrt(sumSq / Double(numFrames)))
					levelsDB[ch] = toDBFS(rms)
				}
			} else {
				// Unsupported packed integer width (e.g., 24-bit). Skip.
				return []
			}
		}
	} else {
		// Unsupported format (e.g., compressed). Skip.
		return []
	}

	return levelsDB
}

extension FrameSourceAudioMeter {
	static func preview(level: Float = -13, maxHold: Float = -4, channels: Int = 2) -> Self {
		let meter = Self(source: MockFrameSource())

		meter.lastUpdateTime = meter.date.now
		let maxTime = CMTime(seconds: 0, preferredTimescale: 90)
		let time = CMTime(seconds: 1, preferredTimescale: 90)
		meter._channelLevelsDB = .init(
			[
				[
					(maxTime, maxHold),
					(time, level),
				],
				[
					(maxTime, maxHold - 1),
					(time, level - 2),
				],
				[
					(maxTime, maxHold + 2),
					(time, level + 1),
				],
				[
					(maxTime, maxHold + 2),
					(time, level + 2),
				],
				[
					(maxTime, maxHold - 4),
					(time, level - 4),
				],
				[
					(maxTime, maxHold - 4),
					(time, level - 3),
				],
				[
					(maxTime, maxHold + 3),
					(time, level + 3),
				],
				[
					(maxTime, maxHold + 3),
					(time, level + 4),
				],
			]
			.prefix(channels),
		)

		return meter
	}

	static func previewAnimated(channels: Int = 2) -> Self {
		let meter = Self(source: MockFrameSource())
		meter._channelLevelsDB = Array(repeating: [], count: channels)
		meter.lastUpdateTime = meter.date.now

		_ = Task { [weak meter] in
			var baseDB: Float = -45

			while let meter {
				baseDB = max(min(baseDB + Float.random(in: -1 ... 1), 0), -60)

				meter.lastUpdateTime = meter.date.now
				for channel in 0 ..< channels {
					meter._channelLevelsDB[channel].append((.init(seconds: 0, preferredTimescale: 90), baseDB + Float.random(in: -1 ... 1)))
					meter._channelLevelsDB[channel] = meter._channelLevelsDB[channel].suffix(90 * 2)
				}

				try await Task.sleep(for: .seconds(1 / 90))
			}
		}

		return meter
	}
}
