// import AsyncAlgorithms
import AVFoundation
import CoreImage
import IssueReporting
import Metal
import NDI
import Sharing
import VideoToolbox

actor StreamSession {
	let player: NDIPlayer
	let frameRate: CMTimeScale = 60

	private var lastVideoTime: CMTime = .zero
	private var lastAudioTime: CMTime = .zero

	private var maxTime: CMTime {
		max(lastVideoTime, lastAudioTime)
	}

	private var minTime: CMTime {
		min(lastVideoTime, lastAudioTime)
	}

	private var activeItem: String = ""

	init(player: NDIPlayer, activeItem: String) {
		self.player = player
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
		if let last = writerSessions.last {
			let endTime = maxTime

			last.stop(at: endTime)
		}
	}

	private var writerSessions: [WriterSession] = []

	func run() async throws {
		while !Task.isCancelled {
			// in order to let the audio pre-warm, start after 1 segment interval
			let startTime = CMTime(seconds: 1, preferredTimescale: 30)

			lastVideoTime = startTime
			lastAudioTime = startTime

			let frames = player.frames()

			for await frame in frames {
				func writerSession(at presentationTime: CMTime) throws -> WriterSession? {
					if let existing = writerSessions.first(where: { $0.isValid(for: presentationTime) }) {
						return existing
					} else if !writerSessions.contains(where: { $0.isCurrent() }) {
						let writerSession = try WriterSession(
							startTime: presentationTime,
							name: activeItem
						)
						writerSessions.append(writerSession)

						return writerSession
					} else {
						return nil
					}
				}

				do {
					switch frame {
					case let .audio(frame):
						let sampleBuffer = try frame.sampleBuffer()

						let presentationTime = sampleBuffer.outputPresentationTimeStamp

						guard let writerSession = try writerSession(at: presentationTime) else { continue }

						try writerSession.append(sampleBuffer)

						lastAudioTime = sampleBuffer.outputPresentationTimeStamp + sampleBuffer.outputDuration
					case let .video(frame):
						let presentationTime = frame.presentationTime()
							.convertScale(frameRate, method: .default)
						let duration = CMTime(value: 1, timescale: frameRate)

						guard let writerSession = try writerSession(at: presentationTime) else { continue }

						// ideally presentationTime == lastVideoTime (because we add duration) but frames could also be skipped
						if presentationTime < lastVideoTime {
							log.debug("video frame too soon, skipping")
							continue
						}

						guard let pixelBuffer = frame.pixelBuffer else {
							fatalError("could not create ndi sample buffer")
							continue
						}

						let image = CIImage(cvPixelBuffer: pixelBuffer)

						try withExtendedLifetime(image) {
							try writerSession.append(image, presentationTime: presentationTime, duration: duration)
						}

						lastVideoTime = presentationTime + duration
					case .metadata:
						print("metadata")
					case .statusChange:
						print("statusChange")
					case .none:
						print("none")
					case .unknown:
						print("unknown")
					}

					while let first = writerSessions.first, let endTime = first.endTime, endTime < minTime {
						first.close()
						writerSessions.removeAll(where: { $0 === first })
					}
				} catch {
					log.error(error)
					reportIssue("writing failed: \(error)")

					try chop()
				}
			}
		}

		for writerSession in writerSessions {
			writerSession.stop(at: maxTime)
			writerSession.close()
		}
	}
}

final class WriterSession {
	enum Error: Swift.Error {
		case assetWriterVideoInputNotReady
		case assetWriterAudioInputNotReady

		case pixelBufferPoolUnavailable
		case pixelBufferLockFailed(CVReturn)
		case pixelBufferCreateFailed(CVReturn)
	}

	let assetWriter: AVAssetWriter

	let audioInput: AVAssetWriterInput

	let videoInput: AVAssetWriterInput
	let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor
	let context: CIContext

	var startTime: CMTime

	let size: CGSize

	var endTime: CMTime?

	var name: String

	init(
		startTime: CMTime,
		name: String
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
			.appendingPathExtension(for: UTType.quickTimeMovie)

		try FileManager.default.createDirectory(
			at: url.deletingLastPathComponent(),
			withIntermediateDirectories: true
		)

		assetWriter = try AVAssetWriter(url: url, fileType: .mov)
		assetWriter.shouldOptimizeForNetworkUse = false
		assetWriter.movieFragmentInterval = .init(seconds: 60, preferredTimescale: 30)

		audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
			AVFormatIDKey: kAudioFormatMPEG4AAC,

			AVSampleRateKey: 48000,
			AVNumberOfChannelsKey: 1,
			AVEncoderBitRateKey: 128 * 1024,
		])
		audioInput.expectsMediaDataInRealTime = true
		assetWriter.add(audioInput)

		// TODO: detect source size?
		size = CGSize(width: 1920 * 2, height: 1080 * 2)
		let bitrate = 30 * 1000 * 1000
		videoInput = AVAssetWriterInput(
			mediaType: .video,
			outputSettings: [
				AVVideoCodecKey: AVVideoCodecType.hevc,
				AVVideoWidthKey: size.width,
				AVVideoHeightKey: size.height,

				AVVideoCompressionPropertiesKey: [
					kVTCompressionPropertyKey_AverageBitRate: bitrate,
					kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
//					kVTCompressionPropertyKey_TargetQualityForAlpha: 0.5, // also set AVVideoCodecKey to hevcWithAlpha and fileType to mov
				],
			]
		)
		videoInput.expectsMediaDataInRealTime = true
		pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
			assetWriterInput: videoInput,
			sourcePixelBufferAttributes: [
				kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
				kCVPixelBufferWidthKey as String: size.width,
				kCVPixelBufferHeightKey as String: size.height,
				kCVPixelBufferMetalCompatibilityKey as String: true,
			]
		)
		context = CIContext(options: [
			.workingColorSpace: NSNull(),
			.outputColorSpace: NSNull(),
			.allowLowPower: true,
		])
		assetWriter.add(videoInput)

		assetWriter.initialSegmentStartTime = startTime
		assetWriter.startWriting()
		assetWriter.startSession(atSourceTime: startTime)
	}

	func append(_ sampleBuffer: CMSampleBuffer) throws {
		try assetWriter.checkWritable()

		guard audioInput.isReadyForMoreMediaData else {
			throw Error.assetWriterAudioInputNotReady
		}

		if !audioInput.append(sampleBuffer) {
			try assetWriter.checkWritable()
			fatalError("append failed but no error?")
		}
	}

	func append(_ image: CIImage, presentationTime: CMTime, duration: CMTime) throws {
		try assetWriter.checkWritable()

		guard pixelBufferAdaptor.assetWriterInput.isReadyForMoreMediaData else {
			throw Error.assetWriterVideoInputNotReady
		}

		let size = AVMakeRect(
			aspectRatio: image.extent.size,
			insideRect: CGRect(
				origin: .zero,
				size: CGSize(
					width: size.width,
					height: size.height
				)
			)
		)
		let transformedImage = image
			.transformed(by: CGAffineTransform(
				scaleX: size.size.width / image.extent.size.width,
				y: size.size.height / image.extent.size.height
			))

		guard let pixelBufferPool = pixelBufferAdaptor.pixelBufferPool else {
			throw Error.pixelBufferPoolUnavailable
		}

		var maybePixelBuffer: CVPixelBuffer?
		let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pixelBufferPool, &maybePixelBuffer)
		guard let pixelBuffer = maybePixelBuffer, status == kCVReturnSuccess else {
			throw Error.pixelBufferCreateFailed(status)
		}

		context.render(transformedImage, to: pixelBuffer)

		let lockStatus = CVPixelBufferLockBaseAddress(pixelBuffer, [])
		guard lockStatus == kCVReturnSuccess else {
			throw Error.pixelBufferLockFailed(lockStatus)
		}
		defer { assert(CVPixelBufferUnlockBaseAddress(pixelBuffer, []) == kCVReturnSuccess) }

		let result = pixelBufferAdaptor.append(
			pixelBuffer,
			withPresentationTime: presentationTime
		)

		if !result {
			try assetWriter.checkWritable()
		}
	}

	func stop(at time: CMTime) {
		guard endTime == nil else { return }
		self.endTime = time
	}

	func close() {
		audioInput.markAsFinished()
		videoInput.markAsFinished()

		guard let endTime else {
			assetWriter.cancelWriting()
			return
		}

		guard assetWriter.status == .writing else { return }

		assetWriter.endSession(atSourceTime: endTime)
		assetWriter.finishWriting {}
	}

	func isValid(for time: CMTime) -> Bool {
		guard assetWriter.status == .writing else { return false }
		guard time >= startTime else { return false }

		if let endTime {
			return time < endTime
		}

		return true
	}
	
	func isCurrent() -> Bool {
		return endTime != nil && assetWriter.status == .writing
	}
}

struct CVError: Error {
	var status: CVReturn
}
