import AVFoundation

actor AVDeviceFrameSource: FrameSource {
	let id: ConnectionID

	let videoDevice: AVCaptureDevice?
	let audioDevice: AVCaptureDevice?

	nonisolated let name: String

	nonisolated let connectionType: ConnectionID

	nonisolated let hasAudio: Bool

	nonisolated let hasVideo: Bool

	let captureSession = AVCaptureSession()
	let captureAudioOutput = AVCaptureAudioDataOutput()
	let captureVideoOutput = AVCaptureVideoDataOutput()
	let delegate = SampleBufferDelegate()

	init?(source: Source) {
		let videoDeviceID = source.connectionType.videoDeviceID
		let audioDeviceID = source.connectionType.audioDeviceID
		let videoDevice = videoDeviceID
			.flatMap(AVCaptureDevice.init(uniqueID:))
			.flatMap { $0.hasMediaType(.video) ? $0 : nil }
		let audioDevice = audioDeviceID
			.flatMap(AVCaptureDevice.init(uniqueID:))
			.flatMap { $0.hasMediaType(.audio) ? $0 : nil }

		guard
			videoDeviceID == nil || videoDevice != nil,
			audioDeviceID == nil || audioDevice != nil,
			videoDevice != nil || audioDevice != nil
		else { return nil }

		self.id = source.connectionType
		self.videoDevice = videoDevice
		self.audioDevice = audioDevice

		self.name = source.name
		self.connectionType = source.connectionType

		self.hasAudio = audioDevice != nil
		self.hasVideo = videoDevice != nil

		let formatConfig = source.avDeviceFormatConfig
		var isConfiguring = false

		do {
			captureSession.beginConfiguration()
			isConfiguring = true

			var inputsByDeviceID: [String: AVCaptureDeviceInput] = [:]
			for device in [videoDevice, audioDevice].compactMap(\.self)
				where inputsByDeviceID[device.uniqueID] == nil
			{
				let captureDeviceInput = try AVCaptureDeviceInput(device: device)
				guard captureSession.canAddInput(captureDeviceInput) else {
					throw ConfigurationError.cannotAddInput(device.localizedName)
				}
				captureSession.addInputWithNoConnections(captureDeviceInput)
				inputsByDeviceID[device.uniqueID] = captureDeviceInput
			}

			if let audioDevice,
			   let audioInput = inputsByDeviceID[audioDevice.uniqueID]
			{
				captureAudioOutput.setSampleBufferDelegate(
					delegate,
					queue: delegate.queue,
				)
				guard captureSession.canAddOutput(captureAudioOutput) else {
					throw ConfigurationError.cannotAddOutput(.audio)
				}
				captureSession.addOutputWithNoConnections(captureAudioOutput)

				let audioPorts = audioInput.ports.filter { $0.mediaType == .audio }
				let audioConnection = AVCaptureConnection(
					inputPorts: audioPorts,
					output: captureAudioOutput,
				)
				guard !audioPorts.isEmpty,
				      captureSession.canAddConnection(audioConnection)
				else {
					throw ConfigurationError.cannotAddConnection(.audio)
				}
				captureSession.addConnection(audioConnection)
			}

			if let videoDevice,
			   let videoInput = inputsByDeviceID[videoDevice.uniqueID]
			{
				captureVideoOutput.setSampleBufferDelegate(
					delegate,
					queue: delegate.queue,
				)
				guard captureSession.canAddOutput(captureVideoOutput) else {
					throw ConfigurationError.cannotAddOutput(.video)
				}
				captureSession.addOutputWithNoConnections(captureVideoOutput)

				let videoPorts = videoInput.ports.filter { $0.mediaType == .video }
				let videoConnection = AVCaptureConnection(
					inputPorts: videoPorts,
					output: captureVideoOutput,
				)
				guard !videoPorts.isEmpty,
				      captureSession.canAddConnection(videoConnection)
				else {
					throw ConfigurationError.cannotAddConnection(.video)
				}
				captureSession.addConnection(videoConnection)
			}

			captureSession.commitConfiguration()
			isConfiguring = false
			captureSession.startRunning()
			// On macOS, startRunning() applies the session preset, so choose the
			// device format afterward to keep it from being overwritten.
			if let videoDevice {
				try Self.configure(device: videoDevice, formatConfig: formatConfig)
			}
		} catch {
			if isConfiguring {
				captureSession.commitConfiguration()
			}
			log.error("AVDeviceFrameSource: Failed to configure device: \(error)")
			return nil
		}
	}

	func update(formatConfig: AVDeviceFormatConfig) {
		guard let videoDevice else { return }

		do {
			try Self.configure(device: videoDevice, formatConfig: formatConfig)
		} catch {
			log.error("AVDeviceFrameSource: Failed to update device format", error)
		}
	}

	private enum ConfigurationError: Error {
		case cannotAddInput(String)
		case cannotAddOutput(AVMediaType)
		case cannotAddConnection(AVMediaType)
	}

	private static func configure(device: AVCaptureDevice, formatConfig: AVDeviceFormatConfig) throws {
		guard device.hasMediaType(.video) else { return }

		try device.lockForConfiguration()
		defer { device.unlockForConfiguration() }

		guard let selectedFormat = formatConfig.selectFormat(from: device.formats) else {
			log.warning("AVDeviceFrameSource: No format selected, using device default")
			return
		}

		let dimensions = selectedFormat.formatDescription.dimensions
		log.debug("AVDeviceFrameSource: Selecting format \(dimensions.width)x\(dimensions.height) (mode: \(formatConfig.mode))")
		device.activeFormat = selectedFormat

		let frameRateRanges = selectedFormat.videoSupportedFrameRateRanges
		let supportedFrameRateRanges = frameRateRanges.map {
			$0.minFrameRate ... $0.maxFrameRate
		}
		if let rangeIndex = formatConfig.selectFrameRateRangeIndex(from: supportedFrameRateRanges),
		   let frameRate = formatConfig.selectFrameRate(from: supportedFrameRateRanges)
		{
			let range = frameRateRanges[rangeIndex]
			let proposedFrameDuration = CMTime(seconds: 1 / frameRate, preferredTimescale: 1_000_000_000)
			let frameDuration = clampedFrameDuration(
				proposedFrameDuration,
				minimum: range.minFrameDuration,
				maximum: range.maxFrameDuration,
			)
			device.activeVideoMinFrameDuration = frameDuration
			device.activeVideoMaxFrameDuration = frameDuration
			log.debug("AVDeviceFrameSource: Set frame rate to \(frameRate) fps")
		}

		let finalDimensions = device.activeFormat.formatDescription.dimensions
		log.info("AVDeviceFrameSource: Final format is \(finalDimensions.width)x\(finalDimensions.height)")
	}

	nonisolated func frames() -> any AsyncSequence<Frame, Never> {
		let (stream, continuation) = AsyncStream.makeStream(of: Frame.self)

		delegate.add(continuation)

		return stream
	}

	final class SampleBufferDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
		let queue = DispatchQueue(label: "SampleBufferDelegate")

		private var continuations: [AsyncStream<Frame>.Continuation] = []

		func add(_ continuation: AsyncStream<Frame>.Continuation) {
			queue.async {
				self.continuations.append(continuation)
			}
		}

		func captureOutput(
			_ output: AVCaptureOutput,
			didOutput sampleBuffer: CMSampleBuffer,
			from connection: AVCaptureConnection,
		) {
			for continuation in continuations {
				if output is AVCaptureAudioDataOutput {
					continuation.yield(Frame.audio(sampleBuffer))
				} else {
					continuation.yield(Frame.video(sampleBuffer))
				}
			}
		}
	}
}

func clampedFrameDuration(_ duration: CMTime, minimum: CMTime, maximum: CMTime) -> CMTime {
	if CMTimeCompare(duration, minimum) < 0 {
		return minimum
	}
	if CMTimeCompare(duration, maximum) > 0 {
		return maximum
	}
	return duration
}

extension CMSampleBuffer: VideoFrame, AudioFrame {
	public var presentationTime: CMTime {
		self.presentationTimeStamp
	}

	public var resolution: CGSize {
		guard let imageBuffer else { return .zero }

		let width = CVPixelBufferGetWidth(imageBuffer)
		let height = CVPixelBufferGetHeight(imageBuffer)

		return CGSize(width: width, height: height)
	}

	public var sampleRate: Int {
		if let formatDescription = self.formatDescription {
			let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)
			if let asbd {
				return Int(asbd.pointee.mSampleRate)
			}
		}

		return 48000
	}

	public var numberOfChannels: Int {
		if let formatDescription = self.formatDescription {
			let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)
			if let asbd {
				return Int(asbd.pointee.mChannelsPerFrame)
			}
		}

		return 1
	}

	public var sampleBuffer: CMSampleBuffer? {
		self
	}
}
