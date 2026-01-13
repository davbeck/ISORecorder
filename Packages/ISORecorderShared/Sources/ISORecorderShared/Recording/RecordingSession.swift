// import AsyncAlgorithms
import AVFoundation
import CoreImage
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

	private var activeItem: String = ""

	nonisolated let info = StreamSessionInfo()

	init(connectionID: ConnectionID, frameSource: any FrameSource, activeItem: String) {
		self.connectionID = connectionID
		self.frameSource = frameSource
		self.activeItem = activeItem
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

	func stop() {
		runTask = nil
	}

	func update(activeItem: String) throws {
		guard self.activeItem != activeItem else { return }

		self.activeItem = activeItem

		try chop()
	}

	func chop() throws {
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

						let writerSession: AudioWriterSession
						if let existing = audioWriterSession, existing.isValid(for: presentationTime) {
							writerSession = existing
						} else {
							writerSession = try AudioWriterSession(
								startTime: presentationTime,
								name: activeItem
							)
							audioWriterSession = writerSession

							if recordingDurationEnabled {
								await self.info.startAudio(at: presentationTime)
							}
						}

						try writerSession.appendAudio(sampleBuffer)

						lastAudioTime = sampleBuffer.outputPresentationTimeStamp + sampleBuffer.outputDuration

						if recordingDurationEnabled {
//							Task { @MainActor [lastAudioTime] in
								self.info.audioInfo?.lastTime = lastAudioTime
//							}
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
								size: frame.resolution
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
//							Task { @MainActor [lastVideoTime] in
								self.info.videoInfo?.lastTime = lastVideoTime
//							}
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
		type: AVFileType
	) throws {
		@Shared(.configuration) var configuration

		self.startTime = startTime
		self.name = name

		let date = Date.now.formatted(
			Date.ISO8601FormatStyle(
				dateSeparator: .dash,
				timeZone: .autoupdatingCurrent
			)
			.year().month().day()
		)
		let time = Date.now.formatted(
			Date.ISO8601FormatStyle(
				dateSeparator: .dash,
				timeZone: .autoupdatingCurrent
			)
			.time(includingFractionalSeconds: true)
		)
		.replacingOccurrences(of: ":", with: ".")
		let section: String
		if name.isEmpty {
			section = time
		} else {
			section = "\(time) \(name)"
		}
		let url = configuration.recordingDirectory
			.appending(component: date)
			.appending(component: section)
			.appendingPathExtension(for: UTType(type.rawValue) ?? .quickTimeMovie)

		try FileManager.default.createDirectory(
			at: url.deletingLastPathComponent(),
			withIntermediateDirectories: true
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

	init(
		startTime: CMTime,
		name: String
	) throws {
		audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
			AVFormatIDKey: kAudioFormatMPEG4AAC,

			AVSampleRateKey: 48000,
			AVNumberOfChannelsKey: 1,
			AVEncoderBitRateKey: 128_000,
		])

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

final class VideoWriterSession: WriterSession {
	let videoInput: AVAssetWriterInput

	let size: CGSize

	init(
		startTime: CMTime,
		name: String,
		size: CGSize
	) throws {
		@Feature(.useShortKeyframeInterval) var useShortKeyframeInterval: Bool

		self.size = size

		// h.264
		let bitrate = if size.width * size.height > 1920 * 1080 {
			30 * 1000 * 1000
		} else {
			15 * 1000 * 1000
		}

		var videoCompressionProperties: [CFString: Any] = [
			kVTCompressionPropertyKey_AverageBitRate: bitrate,
			kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_5_2,
		]
		if useShortKeyframeInterval {
			videoCompressionProperties[kVTCompressionPropertyKey_MaxKeyFrameInterval] = 1
		}

		videoInput = AVAssetWriterInput(
			mediaType: .video,
			outputSettings: [
				AVVideoCodecKey: AVVideoCodecType.h264,
				AVVideoWidthKey: size.width,
				AVVideoHeightKey: size.height,

				AVVideoCompressionPropertiesKey: videoCompressionProperties,
			]
		)

		// hevc
//		let bitrate = if size.width * size.height > 1920 * 1080 {
//			15 * 1000 * 1000
//		} else {
//			8 * 1000 * 1000
//		}
//		videoInput = AVAssetWriterInput(
//			mediaType: .video,
//			outputSettings: [
//				AVVideoCodecKey: AVVideoCodecType.hevc,
//				AVVideoWidthKey: size.width,
//				AVVideoHeightKey: size.height,
//
//				AVVideoCompressionPropertiesKey: [
//					kVTCompressionPropertyKey_AverageBitRate: bitrate,
//					kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
//					//					kVTCompressionPropertyKey_TargetQualityForAlpha: 0.5, // also set AVVideoCodecKey to hevcWithAlpha and fileType to mov
//				],
//			]
//		)

		// prores
//		videoInput = AVAssetWriterInput(
//			mediaType: .video,
//			outputSettings: [
//				AVVideoCodecKey: AVVideoCodecType.proRes422, // proRes4444 for alpha
//				AVVideoWidthKey: size.width,
//				AVVideoHeightKey: size.height,
//			]
//		)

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
