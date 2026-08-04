import AVFoundation

actor AVDeviceFrameSource: FrameSource {
	let id: ConnectionID

	let device: AVCaptureDevice

	nonisolated let name: String

	nonisolated let connectionType: ConnectionID

	nonisolated let hasAudio: Bool

	nonisolated let hasVideo: Bool

	let captureSession = AVCaptureSession()
	let captureAudioOutput = AVCaptureAudioDataOutput()
	let captureVideoOutput = AVCaptureVideoDataOutput()
	let delegate = SampleBufferDelegate()

	init?(source: Source) {
		guard
			let deviceID = source.connectionType.deviceID,
			let device = AVCaptureDevice(uniqueID: deviceID)
		else { return nil }

		self.id = source.connectionType
		self.device = device

		self.name = source.name
		self.connectionType = source.connectionType

		self.hasAudio = device.hasMediaType(.audio)
		self.hasVideo = device.hasMediaType(.video)

		let formatConfig = source.avDeviceFormatConfig

		do {
			captureSession.beginConfiguration()

			let captureDeviceInput = try AVCaptureDeviceInput(device: device)
			if captureSession.canAddInput(captureDeviceInput) {
				captureSession.addInput(captureDeviceInput)
			} else {
				fatalError()
			}

			if device.hasMediaType(.audio) {
				captureAudioOutput.setSampleBufferDelegate(
					delegate,
					queue: delegate.queue,
				)
				captureSession.addOutput(captureAudioOutput)
			}

			if device.hasMediaType(.video) {
				captureVideoOutput.setSampleBufferDelegate(
					delegate,
					queue: delegate.queue,
				)
				captureSession.addOutput(captureVideoOutput)
			}

			captureSession.commitConfiguration()
			captureSession.startRunning()
			// On macOS, startRunning() applies the session preset, so choose the
			// device format afterward to keep it from being overwritten.
			try Self.configure(device: device, formatConfig: formatConfig)
		} catch {
			log.error("AVDeviceFrameSource: Failed to configure device: \(error)")
			return nil
		}
	}

	func update(formatConfig: AVDeviceFormatConfig) {
		do {
			try Self.configure(device: device, formatConfig: formatConfig)
		} catch {
			log.error("AVDeviceFrameSource: Failed to update device format", error)
		}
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

		if let maxFrameRateRange = selectedFormat.videoSupportedFrameRateRanges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) {
			device.activeVideoMinFrameDuration = maxFrameRateRange.minFrameDuration
			device.activeVideoMaxFrameDuration = maxFrameRateRange.minFrameDuration
			log.debug("AVDeviceFrameSource: Set frame rate to \(maxFrameRateRange.maxFrameRate) fps")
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
