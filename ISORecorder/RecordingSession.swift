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
		if let last = audioWriterSessions.last {
			let endTime = lastAudioTime

			last.stop(at: endTime)
		}

		if let last = videoWriterSessions.last {
			let endTime = lastVideoTime

			last.stop(at: endTime)
		}
	}

	private var audioWriterSessions: [AudioWriterSession] = []
	private var videoWriterSessions: [VideoWriterSession] = []

	func run() async throws {
		while !Task.isCancelled {
			// in order to let the audio pre-warm, start after 1 segment interval
			let startTime = CMTime(seconds: 1, preferredTimescale: 30)

			lastVideoTime = startTime
			lastAudioTime = startTime

			let frames = player.frames()

			for await frame in frames {
				do {
					switch frame {
					case let .audio(frame):
						let sampleBuffer = try frame.sampleBuffer()

						let presentationTime = sampleBuffer.outputPresentationTimeStamp

						let writerSession: AudioWriterSession
						if let existing = audioWriterSessions.first(where: { $0.isValid(for: presentationTime) }) {
							writerSession = existing
						} else if !audioWriterSessions.contains(where: { $0.isCurrent() }) {
							writerSession = try AudioWriterSession(
								startTime: presentationTime,
								name: activeItem
							)
							audioWriterSessions.append(writerSession)
						} else {
							continue
						}

						try writerSession.appendAudio(sampleBuffer)

						lastAudioTime = sampleBuffer.outputPresentationTimeStamp + sampleBuffer.outputDuration
					case let .video(frame):
						let presentationTime = frame.presentationTime()

						let writerSession: VideoWriterSession
						if let existing = videoWriterSessions.first(where: { $0.isValid(for: presentationTime) }) {
							if existing.size == frame.resolution {
								writerSession = existing
							} else {
								existing.stop(at: lastVideoTime)

								writerSession = try VideoWriterSession(
									startTime: presentationTime,
									name: activeItem,
									size: frame.resolution
								)
								videoWriterSessions.append(writerSession)
							}
						} else if !videoWriterSessions.contains(where: { $0.isCurrent() }) {
							writerSession = try VideoWriterSession(
								startTime: presentationTime,
								name: activeItem,
								size: frame.resolution
							)
							videoWriterSessions.append(writerSession)
						} else {
							continue
						}

						// ideally presentationTime == lastVideoTime (because we add duration) but frames could also be skipped
						if presentationTime < lastVideoTime {
							log.debug("video frame too soon, skipping")
							continue
						}

						guard let sampleBuffer = frame.sampleBuffer else {
							fatalError("could not create ndi sample buffer")
							continue
						}

						try writerSession.appendVideo(sampleBuffer)

						lastVideoTime = presentationTime
					case .metadata:
						print("metadata")
					case .statusChange:
						print("statusChange")
					case .none:
						print("none")
					case .unknown:
						print("unknown")
					}

					while let first = audioWriterSessions.first, let endTime = first.endTime, endTime < minTime {
						first.close()
						audioWriterSessions.removeAll(where: { $0 === first })
					}
					while let first = videoWriterSessions.first, let endTime = first.endTime, endTime < minTime {
						first.close()
						videoWriterSessions.removeAll(where: { $0 === first })
					}
				} catch {
					log.error(error)
					reportIssue("writing failed: \(error)")

					try chop()
				}
			}
		}

		for writerSession in audioWriterSessions {
			writerSession.stop(at: maxTime)
			writerSession.close()
		}
		for writerSession in videoWriterSessions {
			writerSession.stop(at: maxTime)
			writerSession.close()
		}
	}
}

class WriterSession {
	enum Error: Swift.Error {
		case assetWriterVideoInputNotReady
		case assetWriterAudioInputNotReady

		case pixelBufferPoolUnavailable
		case pixelBufferLockFailed(CVReturn)
		case pixelBufferCreateFailed(CVReturn)
	}

	let assetWriter: AVAssetWriter

	var startTime: CMTime

	var endTime: CMTime?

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

	func stop(at time: CMTime) {
		guard endTime == nil else { return }
		self.endTime = time
	}

	func close() {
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
		endTime != nil && assetWriter.status == .writing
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
			AVEncoderBitRateKey: 128 * 1024,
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
			throw Error.assetWriterAudioInputNotReady
		}

		if !audioInput.append(sampleBuffer) {
			try assetWriter.checkWritable()
			fatalError("append failed but no error?")
		}
	}

	override func close() {
		audioInput.markAsFinished()

		super.close()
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
		self.size = size

		let bitrate = 15 * 1000 * 1000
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

		try super.init(startTime: startTime, name: name, type: .mov)

		videoInput.expectsMediaDataInRealTime = true
		assetWriter.add(videoInput)

		assetWriter.startWriting()
		assetWriter.startSession(atSourceTime: startTime)
	}

	func appendVideo(_ sampleBuffer: CMSampleBuffer) throws {
		try assetWriter.checkWritable()

		guard videoInput.isReadyForMoreMediaData else {
			throw Error.assetWriterVideoInputNotReady
		}

		if !videoInput.append(sampleBuffer) {
			try assetWriter.checkWritable()
			fatalError("append failed but no error?")
		}
	}

	override func close() {
		videoInput.markAsFinished()

		super.close()
	}
}

struct CVError: Error {
	var status: CVReturn
}
