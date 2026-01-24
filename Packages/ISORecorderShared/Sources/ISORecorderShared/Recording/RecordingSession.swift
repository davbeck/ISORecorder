// import AsyncAlgorithms
import AVFoundation
import CoreImage
import Dependencies
import IssueReporting
import Metal
import NDI
import Sharing
import VideoToolbox

public actor StreamSession {
	@Feature(.recordingDuration) private var recordingDurationEnabled

	let connectionID: ConnectionID
	let frameSource: any FrameSource

	private var lastVideoTime: CMTime = .zero
	private var lastAudioTime: CMTime = .zero

	private var maxTime: CMTime {
		max(lastVideoTime, lastAudioTime)
	}

	private var minTime: CMTime {
		min(lastVideoTime, lastAudioTime)
	}

	private var activeItem: String = "" {
		didSet {
			guard activeItem != oldValue else { return }
			videoWriterSession = nil
			audioWriterSession = nil
		}
	}

	var videoEncodingConfig: VideoEncodingConfig {
		didSet {
			guard videoEncodingConfig != oldValue else { return }
			videoWriterSession = nil
		}
	}

	var audioEncodingConfig: AudioEncodingConfig {
		didSet {
			guard audioEncodingConfig != oldValue else { return }
			audioWriterSession = nil
		}
	}

	nonisolated let info = StreamSessionInfo()

	init(
		connectionID: ConnectionID,
		frameSource: any FrameSource,
		activeItem: String,
		videoEncodingConfig: VideoEncodingConfig,
		audioEncodingConfig: AudioEncodingConfig,
	) {
		self.connectionID = connectionID
		self.frameSource = frameSource
		self.activeItem = activeItem

		self.videoEncodingConfig = videoEncodingConfig
		self.audioEncodingConfig = audioEncodingConfig
	}

	private var runTask: Task<Void, Never>? {
		didSet {
			oldValue?.cancel()
		}
	}

	func start() {
		guard runTask == nil else { return }

		runTask = Task(priority: .high) {
			do {
				try await self.run()
			} catch {
				log.error(error)
			}
		}
	}

	func stop() async {
		let task = runTask

		runTask = nil

		await task?.value
	}

	func update(
		activeItem: String,
		videoEncodingConfig: VideoEncodingConfig,
		audioEncodingConfig: AudioEncodingConfig,
	) {
		self.activeItem = activeItem

		self.videoEncodingConfig = videoEncodingConfig
		self.audioEncodingConfig = audioEncodingConfig
	}

	func chop() {
		audioWriterSession = nil

		videoWriterSession = nil
	}

	private var audioWriterSession: AudioWriterSession? {
		didSet {
			oldValue?.stop(at: lastAudioTime)
		}
	}

	private var videoWriterSession: VideoWriterSession? {
		didSet {
			oldValue?.stop(at: lastVideoTime)
		}
	}

	func run() async throws {
		while !Task.isCancelled {
			// in order to let the audio pre-warm, start after 1 segment interval
			let startTime = CMTime(seconds: 1, preferredTimescale: 30)

			lastVideoTime = startTime
			lastAudioTime = startTime

			let frames = frameSource.frames()

			for await frame in frames {
				switch frame {
				case let .audio(frame):
					do {
						guard let sampleBuffer = frame.sampleBuffer else {
							fatalError("could not create ndi sample buffer")
							continue
						}

						let presentationTime = sampleBuffer.outputPresentationTimeStamp
						let sampleRate = frame.sampleRate
						let numberOfChannels = frame.numberOfChannels

						let writerSession: AudioWriterSession
						if let existing = audioWriterSession, existing.isValid(for: presentationTime), existing.sampleRate == sampleRate, existing.numberOfChannels == numberOfChannels {
							writerSession = existing
						} else {
							writerSession = try AudioWriterSession(
								startTime: presentationTime,
								name: activeItem,
								sampleRate: sampleRate,
								numberOfChannels: numberOfChannels,
								encodingConfig: audioEncodingConfig,
							)
							audioWriterSession = writerSession

							if recordingDurationEnabled {
								await self.info.startAudio(at: presentationTime)
							}
						}

						try writerSession.appendAudio(sampleBuffer)

						lastAudioTime = sampleBuffer.outputPresentationTimeStamp + sampleBuffer.outputDuration

						if recordingDurationEnabled {
							await self.info.updateAudio(at: lastAudioTime)
						}
					} catch {
						log.error(error)
						audioWriterSession = nil
					}
				case let .video(frame):
					do {
						let presentationTime = frame.presentationTime

						if presentationTime < lastVideoTime {
							log.debug("video frame too soon, skipping")
							continue
						}

						let writerSession: VideoWriterSession
						if let existing = videoWriterSession, existing.isValid(for: presentationTime), existing.size == frame.resolution {
							writerSession = existing
						} else {
							writerSession = try VideoWriterSession(
								startTime: presentationTime,
								name: activeItem,
								size: frame.resolution,
								encodingConfig: videoEncodingConfig,
							)
							videoWriterSession = writerSession

							if recordingDurationEnabled {
								await self.info.startVideo(at: presentationTime)
							}
						}

						guard let sampleBuffer = frame.sampleBuffer else {
							fatalError("could not create ndi sample buffer")
							continue
						}

						try writerSession.appendVideo(sampleBuffer)

						lastVideoTime = presentationTime

						if recordingDurationEnabled {
							await self.info.updateVideo(at: lastVideoTime)
						}
					} catch {
						log.error(error)
						videoWriterSession = nil
					}
				}
			}
		}

		audioWriterSession?.stop(at: lastAudioTime)
		videoWriterSession?.stop(at: lastVideoTime)
	}
}

class WriterSession {
	enum Error: Swift.Error {
		case pixelBufferPoolUnavailable
		case pixelBufferLockFailed(CVReturn)
		case pixelBufferCreateFailed(CVReturn)
	}

	let assetWriter: AVAssetWriter

	var startTime: CMTime

	var name: String

	init(
		startTime: CMTime,
		name: String,
		type: AVFileType,
	) throws {
		@Dependency(\.date) var date
		@Shared(.configuration) var configuration

		self.startTime = startTime
		self.name = name

		let startDate = date.now.formatted(
			Date.ISO8601FormatStyle(
				dateSeparator: .dash,
				timeZone: .autoupdatingCurrent,
			)
			.year().month().day(),
		)
		let time = date.now.formatted(
			Date.ISO8601FormatStyle(
				dateSeparator: .dash,
				timeZone: .autoupdatingCurrent,
			)
			.time(includingFractionalSeconds: true),
		)
		.replacingOccurrences(of: ":", with: ".")
		let section: String
		if name.isEmpty {
			section = time
		} else {
			section = "\(time) \(name)"
		}
		let url = configuration.recordingDirectory
			.appending(component: startDate)
			.appending(component: section)
			.appendingPathExtension(for: UTType(type.rawValue) ?? .quickTimeMovie)

		try FileManager.default.createDirectory(
			at: url.deletingLastPathComponent(),
			withIntermediateDirectories: true,
		)

		assetWriter = try AVAssetWriter(url: url, fileType: type)
		assetWriter.shouldOptimizeForNetworkUse = false
		assetWriter.movieFragmentInterval = .init(seconds: 60, preferredTimescale: 30)

		assetWriter.initialSegmentStartTime = startTime
	}

	func stop(at endTime: CMTime) {
		guard assetWriter.status == .writing else { return }

		assetWriter.endSession(atSourceTime: endTime)
		assetWriter.finishWriting {}
	}

	func isValid(for time: CMTime) -> Bool {
		guard assetWriter.status == .writing else { return false }
		guard time >= startTime else { return false }

		return true
	}
}

final class AudioWriterSession: WriterSession {
	let audioInput: AVAssetWriterInput

	let sampleRate: Int
	let numberOfChannels: Int

	init(
		startTime: CMTime,
		name: String,
		sampleRate: Int,
		numberOfChannels: Int,
		encodingConfig: AudioEncodingConfig,
	) throws {
		self.sampleRate = sampleRate
		self.numberOfChannels = numberOfChannels

		var outputSettings: [String: Any] = [:]

		let outputNumberOfChannels: Int

		switch encodingConfig.format {
		case let .aac(bitrate: bitrate):
			outputSettings[AVFormatIDKey] = kAudioFormatMPEG4AAC
			outputSettings[AVEncoderBitRateKey] = bitrate

			// if this is greater than 2 we must add AVChannelLayoutKey
			outputNumberOfChannels = min(numberOfChannels, 2) // limit to stereo
		case .pcm:
			outputSettings[AVFormatIDKey] = kAudioFormatLinearPCM
			outputSettings[AVLinearPCMBitDepthKey] = 24
			outputSettings[AVLinearPCMIsBigEndianKey] = false
			outputSettings[AVLinearPCMIsFloatKey] = false
			outputSettings[AVLinearPCMIsNonInterleaved] = false

			outputNumberOfChannels = numberOfChannels

			// Channel layout is required for more than 2 channels
			if outputNumberOfChannels > 2 {
				var channelLayout = AudioChannelLayout()
				channelLayout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(outputNumberOfChannels)
				channelLayout.mChannelBitmap = []
				channelLayout.mNumberChannelDescriptions = 0
				let layoutData = Data(bytes: &channelLayout, count: MemoryLayout<AudioChannelLayout>.size)
				outputSettings[AVChannelLayoutKey] = layoutData
			}
		}

		outputSettings[AVSampleRateKey] = sampleRate
		outputSettings[AVNumberOfChannelsKey] = outputNumberOfChannels

		audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: outputSettings)

		try super.init(startTime: startTime, name: name, type: .m4a)

		audioInput.expectsMediaDataInRealTime = true
		assetWriter.add(audioInput)

		assetWriter.startWriting()
		assetWriter.startSession(atSourceTime: startTime)
	}

	func appendAudio(_ sampleBuffer: CMSampleBuffer) throws {
		try assetWriter.checkWritable()

		guard audioInput.isReadyForMoreMediaData else {
			log.warning("audioInput not ready")
			return
		}

		if !audioInput.append(sampleBuffer) {
			try assetWriter.checkWritable()
		}
	}

	override func stop(at endTime: CMTime) {
		audioInput.markAsFinished()

		super.stop(at: endTime)
	}
}

private func defaultBitrate(for size: CGSize) -> Int {
	if size.width * size.height > 1920 * 1080 {
		return 30 * 1000 * 1000
	} else {
		return 15 * 1000 * 1000
	}
}

final class VideoWriterSession: WriterSession {
	let videoInput: AVAssetWriterInput

	let size: CGSize

	init(
		startTime: CMTime,
		name: String,
		size: CGSize,
		encodingConfig: VideoEncodingConfig,
	) throws {
		@Feature(.useShortKeyframeInterval) var useShortKeyframeInterval: Bool

		self.size = size

		let codec = encodingConfig.codec

		var videoCompressionProperties: [CFString: Any] = [:]

		if !codec.isProRes {
			switch encodingConfig.quality {
			case .constantLow:
				videoCompressionProperties[kVTCompressionPropertyKey_Quality] = 0.25
			case .constantMedium:
				videoCompressionProperties[kVTCompressionPropertyKey_Quality] = 0.50
			case .constantHigh:
				videoCompressionProperties[kVTCompressionPropertyKey_Quality] = 0.75
			case .lossless:
				videoCompressionProperties[kVTCompressionPropertyKey_Quality] = 1.00
			case let .average(bitrate: bitrate):
				videoCompressionProperties[kVTCompressionPropertyKey_AverageBitRate] = bitrate
			}

			if let maxKeyFrameInterval = encodingConfig.maxKeyFrameInterval {
				videoCompressionProperties[kVTCompressionPropertyKey_MaxKeyFrameInterval] = maxKeyFrameInterval
			}
		}

		switch codec {
		case .h264:
			videoCompressionProperties[kVTCompressionPropertyKey_ProfileLevel] = kVTProfileLevel_H264_High_5_2
		case .hevc:
			videoCompressionProperties[kVTCompressionPropertyKey_ProfileLevel] = kVTProfileLevel_HEVC_Main_AutoLevel
		case .hevcWithAlpha:
			videoCompressionProperties[kVTCompressionPropertyKey_ProfileLevel] = kVTProfileLevel_HEVC_Main_AutoLevel
			videoCompressionProperties[kVTCompressionPropertyKey_TargetQualityForAlpha] = 0.75
		case .proRes4444, .proRes422, .proRes422HQ, .proRes422LT, .proRes422Proxy, .appleProRes4444XQ:
			break
		}

		let outputSettings: [String: Any] = [
			AVVideoCodecKey: codec.avCodecType,
			AVVideoCompressionPropertiesKey: videoCompressionProperties,
			AVVideoWidthKey: size.width,
			AVVideoHeightKey: size.height,
		]

		videoInput = AVAssetWriterInput(
			mediaType: .video,
			outputSettings: outputSettings,
		)

		try super.init(startTime: startTime, name: name, type: .mov)

		videoInput.expectsMediaDataInRealTime = true
		assetWriter.add(videoInput)

		assetWriter.startWriting()
		assetWriter.startSession(atSourceTime: startTime)
	}

	func appendVideo(_ sampleBuffer: CMSampleBuffer) throws {
		try assetWriter.checkWritable()

		guard videoInput.isReadyForMoreMediaData else {
			log.warning("videoInput not ready")
			return
		}

		if !videoInput.append(sampleBuffer) {
			try assetWriter.checkWritable()
			fatalError("append failed but no error?")
		}
	}

	override func stop(at endTime: CMTime) {
		videoInput.markAsFinished()

		super.stop(at: endTime)
	}
}

struct CVError: Error {
	var status: CVReturn
}
