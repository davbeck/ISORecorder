import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Synchronization

enum AVDeviceCaptureRebuildDisposition: Equatable, Sendable {
	case healthy
	case waitingForDevice
	case retry
}

typealias AVDeviceCaptureRecoveryScheduler = @Sendable (
	_ queue: DispatchQueue,
	_ delay: Duration,
	_ operation: @escaping @Sendable () -> Void,
) -> Void

final class AVDeviceFrameSource: BufferedFrameSource, @unchecked Sendable {
	static let recoveryRetryDelays: [Duration] = [
		.milliseconds(250),
		.milliseconds(500),
		.seconds(1),
		.seconds(2),
		.seconds(4),
	]

	let id: ConnectionID
	/// Configured track expectations remain stable across disconnects.
	let hasAudio: Bool
	let hasVideo: Bool

	private struct Availability: Sendable {
		var audio = false
		var video = false
	}

	private let availability = Mutex(Availability())

	/// Whether the configured endpoint is currently connected to the session.
	var availableAudio: Bool {
		availability.withLock(\.audio)
	}

	var availableVideo: Bool {
		availability.withLock(\.video)
	}

	private let connectionType: ConnectionID
	private let resolveDevice: @Sendable (String) -> AVCaptureDevice?
	private let notificationCenter: NotificationCenter
	private let recoveryScheduler: AVDeviceCaptureRecoveryScheduler
	private let rebuildDispositionOverride: (@Sendable () -> AVDeviceCaptureRebuildDisposition)?
	private var notificationTokens: [NSObjectProtocol] = []

	private let captureSessionQueue = DispatchQueue(
		label: "AVDeviceFrameSource.captureSession",
		qos: .userInitiated,
	)
	private let captureSessionQueueKey = DispatchSpecificKey<Void>()
	private let captureSession: AVCaptureSession
	private let captureAudioOutput = AVCaptureAudioDataOutput()
	private let captureVideoOutput = AVCaptureVideoDataOutput()
	private let delegate = SampleBufferDelegate()

	/// Accessed only on `captureSessionQueue`.
	private var formatConfig: AVDeviceFormatConfig
	/// Accessed only on `captureSessionQueue`.
	private var activeVideoDevice: AVCaptureDevice?
	/// Accessed only on `captureSessionQueue`.
	private var recoveryRetryCount = 0
	/// Accessed only on `captureSessionQueue`.
	private var isRecoveryScheduled = false
	/// Accessed only on `captureSessionQueue`.
	private var recoveryGeneration = 0

	init?(
		source: Source,
		notificationCenter: NotificationCenter = .default,
		resolveDevice: @escaping @Sendable (String) -> AVCaptureDevice? = { AVCaptureDevice(uniqueID: $0) },
		captureSession: AVCaptureSession = AVCaptureSession(),
		recoveryScheduler: @escaping AVDeviceCaptureRecoveryScheduler = { queue, delay, operation in
			queue.asyncAfter(deadline: .now() + delay.seconds, execute: operation)
		},
		rebuildDispositionOverride: (@Sendable () -> AVDeviceCaptureRebuildDisposition)? = nil,
	) {
		guard source.connectionType.videoDeviceID != nil || source.connectionType.audioDeviceID != nil else {
			return nil
		}

		self.id = source.connectionType
		self.hasAudio = source.connectionType.audioDeviceID != nil
		self.hasVideo = source.connectionType.videoDeviceID != nil
		self.connectionType = source.connectionType
		self.resolveDevice = resolveDevice
		self.notificationCenter = notificationCenter
		self.captureSession = captureSession
		self.recoveryScheduler = recoveryScheduler
		self.rebuildDispositionOverride = rebuildDispositionOverride
		self.formatConfig = source.avDeviceFormatConfig

		captureSessionQueue.setSpecific(key: captureSessionQueueKey, value: ())

		for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
			let token = notificationCenter.addObserver(
				forName: name,
				object: nil,
				queue: nil,
			) { [weak self] notification in
				guard let device = notification.object as? AVCaptureDevice else { return }
				self?.deviceConnectionDidChange(deviceID: device.uniqueID)
			}
			notificationTokens.append(token)
		}

		let runtimeErrorToken = notificationCenter.addObserver(
			forName: AVCaptureSession.runtimeErrorNotification,
			object: captureSession,
			queue: nil,
		) { [weak self] notification in
			let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
			self?.captureSessionRuntimeError(error)
		}
		notificationTokens.append(runtimeErrorToken)

		let interruptionEndedToken = notificationCenter.addObserver(
			forName: AVCaptureSession.interruptionEndedNotification,
			object: captureSession,
			queue: nil,
		) { [weak self] _ in
			self?.captureSessionInterruptionEnded()
		}
		notificationTokens.append(interruptionEndedToken)

		captureSessionQueue.async { [weak self] in
			self?.recoverCaptureSession(resetBackoff: true)
		}
	}

	deinit {
		for token in notificationTokens {
			notificationCenter.removeObserver(token)
		}
		delegate.finish()

		let stopCaptureSession = {
			if self.captureSession.isRunning {
				self.captureSession.stopRunning()
			}
		}
		if DispatchQueue.getSpecific(key: captureSessionQueueKey) != nil {
			stopCaptureSession()
		} else {
			captureSessionQueue.sync(execute: stopCaptureSession)
		}
	}

	func update(formatConfig: AVDeviceFormatConfig) async {
		await withCheckedContinuation { continuation in
			captureSessionQueue.async {
				self.formatConfig = formatConfig
				if let activeVideoDevice = self.activeVideoDevice {
					do {
						try self.configureVideoDevice(activeVideoDevice, formatConfig: formatConfig)
					} catch {
						log.error("AVDeviceFrameSource: Failed to update device format", error)
					}
				}
				continuation.resume()
			}
		}
	}

	func waitUntilIdle() async {
		await withCheckedContinuation { continuation in
			captureSessionQueue.async {
				continuation.resume()
			}
		}
	}

	private func deviceConnectionDidChange(deviceID: String) {
		guard connectionType.containsAVDevice(id: deviceID) else { return }

		captureSessionQueue.async { [weak self] in
			self?.recoverCaptureSession(resetBackoff: true)
		}
	}

	private func captureSessionRuntimeError(_ error: NSError?) {
		if let error {
			log.error("AVDeviceFrameSource: Capture session runtime error", error)
		} else {
			log.error("AVDeviceFrameSource: Capture session runtime error")
		}

		captureSessionQueue.async { [weak self] in
			self?.scheduleCaptureSessionRecovery()
		}
	}

	private func captureSessionInterruptionEnded() {
		captureSessionQueue.async { [weak self] in
			guard let self else { return }
			if self.captureSession.isRunning {
				self.cancelCaptureSessionRecovery(resetBackoff: true)
			} else {
				self.cancelCaptureSessionRecovery(resetBackoff: true)
				self.scheduleCaptureSessionRecovery()
			}
		}
	}

	private func recoverCaptureSession(resetBackoff: Bool) {
		dispatchPrecondition(condition: .onQueue(captureSessionQueue))
		if resetBackoff {
			cancelCaptureSessionRecovery(resetBackoff: true)
		}

		let disposition = rebuildDispositionOverride?() ?? rebuildCaptureSession()
		switch disposition {
		case .healthy, .waitingForDevice:
			cancelCaptureSessionRecovery(resetBackoff: true)
		case .retry:
			scheduleCaptureSessionRecovery()
		}
	}

	private func scheduleCaptureSessionRecovery() {
		dispatchPrecondition(condition: .onQueue(captureSessionQueue))
		guard !isRecoveryScheduled else { return }

		let delayIndex = min(recoveryRetryCount, Self.recoveryRetryDelays.count - 1)
		let delay = Self.recoveryRetryDelays[delayIndex]
		if recoveryRetryCount < Self.recoveryRetryDelays.count {
			recoveryRetryCount += 1
		}
		isRecoveryScheduled = true
		recoveryGeneration &+= 1
		let generation = recoveryGeneration
		recoveryScheduler(captureSessionQueue, delay) { [weak self] in
			guard let self else { return }
			self.runScheduledCaptureSessionRecovery(generation: generation)
		}
	}

	private func runScheduledCaptureSessionRecovery(generation: Int) {
		dispatchPrecondition(condition: .onQueue(captureSessionQueue))
		guard isRecoveryScheduled, recoveryGeneration == generation else { return }

		isRecoveryScheduled = false
		recoverCaptureSession(resetBackoff: false)
	}

	private func cancelCaptureSessionRecovery(resetBackoff: Bool) {
		dispatchPrecondition(condition: .onQueue(captureSessionQueue))
		isRecoveryScheduled = false
		recoveryGeneration &+= 1
		if resetBackoff {
			recoveryRetryCount = 0
		}
	}

	private func rebuildCaptureSession() -> AVDeviceCaptureRebuildDisposition {
		dispatchPrecondition(condition: .onQueue(captureSessionQueue))

		availability.withLock {
			$0.audio = false
			$0.video = false
		}
		activeVideoDevice = nil

		captureSession.beginConfiguration()
		for output in captureSession.outputs {
			captureSession.removeOutput(output)
		}
		for input in captureSession.inputs {
			captureSession.removeInput(input)
		}

		let devices = resolveConfiguredAVDevices(
			for: connectionType,
			resolveDevice: resolveDevice,
			supportsMediaType: { $0.hasMediaType($1) },
		)
		let inputsByDeviceID = addInputs(for: [devices.video, devices.audio].compactMap(\.self))

		let hasAudio = devices.audio
			.flatMap { inputsByDeviceID[$0.uniqueID] }
			.map(addAudioOutput(input:)) ?? false
		let hasVideo = devices.video
			.flatMap { inputsByDeviceID[$0.uniqueID] }
			.map(addVideoOutput(input:)) ?? false

		captureSession.commitConfiguration()

		availability.withLock {
			$0.audio = hasAudio
			$0.video = hasVideo
		}
		activeVideoDevice = hasVideo ? devices.video : nil

		guard hasAudio || hasVideo else {
			if captureSession.isRunning {
				captureSession.stopRunning()
			}

			let disposition = captureSessionRebuildDisposition(
				resolvedAudio: devices.audio != nil,
				configuredAudio: hasAudio,
				resolvedVideo: devices.video != nil,
				configuredVideo: hasVideo,
				isRunning: false,
			)
			if disposition == .waitingForDevice {
				log.warning("AVDeviceFrameSource: No configured capture devices are currently available")
			} else {
				log.error("AVDeviceFrameSource: Available capture devices could not be configured")
			}
			return disposition
		}

		if !captureSession.isRunning {
			captureSession.startRunning()
		}

		// On macOS, startRunning() applies the session preset, so choose the
		// device format afterward to keep it from being overwritten.
		if let activeVideoDevice {
			do {
				try self.configureVideoDevice(activeVideoDevice, formatConfig: formatConfig)
			} catch {
				log.error("AVDeviceFrameSource: Failed to configure video device", error)
			}
		}

		return captureSessionRebuildDisposition(
			resolvedAudio: devices.audio != nil,
			configuredAudio: hasAudio,
			resolvedVideo: devices.video != nil,
			configuredVideo: hasVideo,
			isRunning: captureSession.isRunning,
		)
	}

	private func addInputs(for devices: [AVCaptureDevice]) -> [String: AVCaptureDeviceInput] {
		var inputsByDeviceID: [String: AVCaptureDeviceInput] = [:]

		for device in devices where inputsByDeviceID[device.uniqueID] == nil {
			do {
				let input = try AVCaptureDeviceInput(device: device)
				guard captureSession.canAddInput(input) else {
					log.error("AVDeviceFrameSource: Cannot add input for \(device.localizedName)")
					continue
				}
				captureSession.addInputWithNoConnections(input)
				inputsByDeviceID[device.uniqueID] = input
			} catch {
				log.error("AVDeviceFrameSource: Failed to create input for \(device.localizedName)", error)
			}
		}

		return inputsByDeviceID
	}

	private func addAudioOutput(input: AVCaptureDeviceInput) -> Bool {
		captureAudioOutput.setSampleBufferDelegate(delegate, queue: delegate.queue)
		guard captureSession.canAddOutput(captureAudioOutput) else {
			log.error("AVDeviceFrameSource: Cannot add audio output")
			return false
		}
		captureSession.addOutputWithNoConnections(captureAudioOutput)

		let ports = input.ports.filter { $0.mediaType == .audio }
		let connection = AVCaptureConnection(inputPorts: ports, output: captureAudioOutput)
		guard !ports.isEmpty, captureSession.canAddConnection(connection) else {
			captureSession.removeOutput(captureAudioOutput)
			log.error("AVDeviceFrameSource: Cannot connect audio output")
			return false
		}

		captureSession.addConnection(connection)
		return true
	}

	private func addVideoOutput(input: AVCaptureDeviceInput) -> Bool {
		// A rebuilt connection must not inherit the previous device's requested format.
		captureVideoOutput.videoSettings = nil
		captureVideoOutput.alwaysDiscardsLateVideoFrames = false
		captureVideoOutput.setSampleBufferDelegate(delegate, queue: delegate.queue)
		guard captureSession.canAddOutput(captureVideoOutput) else {
			log.error("AVDeviceFrameSource: Cannot add video output")
			return false
		}
		captureSession.addOutputWithNoConnections(captureVideoOutput)

		let ports = input.ports.filter { $0.mediaType == .video }
		let connection = AVCaptureConnection(inputPorts: ports, output: captureVideoOutput)
		guard !ports.isEmpty, captureSession.canAddConnection(connection) else {
			captureSession.removeOutput(captureVideoOutput)
			log.error("AVDeviceFrameSource: Cannot connect video output")
			return false
		}

		captureSession.addConnection(connection)
		return true
	}

	private func configureVideoDevice(_ device: AVCaptureDevice, formatConfig: AVDeviceFormatConfig) throws {
		try Self.configure(device: device, formatConfig: formatConfig)
		let pixelFormat = preferredCapturePixelFormat(
			nativeFormat: CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription),
			supportedFormats: captureVideoOutput.availableVideoPixelFormatTypes,
		)
		captureVideoOutput.videoSettings = pixelFormat.map {
			[kCVPixelBufferPixelFormatTypeKey as String: $0]
		}

		// Updating output settings reapplies the macOS session preset. Restore the
		// selected device format and frame rate after changing the output format.
		try Self.configure(device: device, formatConfig: formatConfig)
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

	func frames() async -> any AsyncSequence<FrameDelivery, Never> {
		await frames(bufferingPolicy: .recording, onDrop: nil)
	}

	func frames(
		bufferingPolicy: FrameBufferingPolicy,
		onDrop: FrameSourceDropHandler?,
	) async -> any AsyncSequence<FrameDelivery, Never> {
		delegate.frames(bufferingPolicy: bufferingPolicy, onDrop: onDrop)
	}

	func enqueueBoundary(id: UUID) async -> Bool {
		await delegate.yieldIfSubscribed(.boundary(id))
	}

	func synchronizeFrameDelivery() async {
		await delegate.synchronizeDelivery()
	}

	final class SampleBufferDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
		struct Subscription: Sendable {
			var buffer: FrameDeliveryBuffer
		}

		let queue = DispatchQueue(
			label: "AVDeviceFrameSource.sampleBufferDelegate",
			qos: .userInitiated,
		)

		private var subscriptions: [UUID: Subscription] = [:]

		func frames(
			bufferingPolicy: FrameBufferingPolicy,
			onDrop: FrameSourceDropHandler?,
		) -> AsyncStream<FrameDelivery> {
			let id = UUID()
			let buffer = FrameDeliveryBuffer(
				bufferingPolicy: bufferingPolicy,
				onDrop: onDrop,
				onTermination: { [weak self] _ in
					self?.removeSubscription(id: id)
				},
			)

			queue.async {
				self.subscriptions[id] = Subscription(buffer: buffer)
			}

			return buffer.stream
		}

		func removeSubscription(id: UUID) {
			queue.async {
				self.subscriptions[id] = nil
			}
		}

		func finish() {
			queue.async {
				let subscriptions = Array(self.subscriptions.values)
				self.subscriptions.removeAll()
				for subscription in subscriptions {
					subscription.buffer.finish()
				}
			}
		}

		func yieldIfSubscribed(_ frame: Frame) async -> Bool {
			await withCheckedContinuation { continuation in
				queue.async {
					continuation.resume(returning: self.broadcast(frame))
				}
			}
		}

		func yield(_ frame: Frame) async {
			_ = await yieldIfSubscribed(frame)
		}

		func subscriberCount() async -> Int {
			await withCheckedContinuation { continuation in
				queue.async {
					continuation.resume(returning: self.subscriptions.count)
				}
			}
		}

		func synchronizeDelivery() async {
			await withCheckedContinuation { continuation in
				queue.async {
					continuation.resume()
				}
			}
		}

		func captureOutput(
			_ output: AVCaptureOutput,
			didOutput sampleBuffer: CMSampleBuffer,
			from connection: AVCaptureConnection,
		) {
			if output is AVCaptureAudioDataOutput {
				broadcast(.audio(sampleBuffer))
			} else {
				broadcast(.video(sampleBuffer))
			}
		}

		func captureOutput(
			_ output: AVCaptureOutput,
			didDrop sampleBuffer: CMSampleBuffer,
			from connection: AVCaptureConnection,
		) {
			let drop = FrameSourceDrop(
				media: .video,
				cause: .capture,
				presentationTime: sampleBuffer.presentationTimeStamp,
			)
			for subscription in subscriptions.values {
				subscription.buffer.report(drop)
			}
		}

		@discardableResult
		private func broadcast(_ frame: Frame) -> Bool {
			var delivered = false
			for subscription in subscriptions.values {
				if subscription.buffer.yield(frame) {
					delivered = true
				}
			}
			return delivered
		}
	}
}

struct ResolvedAVDevices<Device> {
	var video: Device?
	var audio: Device?
}

func captureSessionRebuildDisposition(
	resolvedAudio: Bool,
	configuredAudio: Bool,
	resolvedVideo: Bool,
	configuredVideo: Bool,
	isRunning: Bool,
) -> AVDeviceCaptureRebuildDisposition {
	let hasResolvedTrack = resolvedAudio || resolvedVideo
	guard hasResolvedTrack else { return .waitingForDevice }

	let hasConfiguredTrack = configuredAudio || configuredVideo
	guard hasConfiguredTrack, isRunning else { return .retry }

	let hasConfigurationFailure = (resolvedAudio && !configuredAudio)
		|| (resolvedVideo && !configuredVideo)
	return hasConfigurationFailure ? .retry : .healthy
}

func resolveConfiguredAVDevices<Device>(
	for connectionID: ConnectionID,
	resolveDevice: (String) -> Device?,
	supportsMediaType: (Device, AVMediaType) -> Bool,
) -> ResolvedAVDevices<Device> {
	let video = connectionID.videoDeviceID
		.flatMap(resolveDevice)
		.flatMap { supportsMediaType($0, .video) ? $0 : nil }
	let audio = connectionID.audioDeviceID
		.flatMap(resolveDevice)
		.flatMap { supportsMediaType($0, .audio) ? $0 : nil }

	return ResolvedAVDevices(video: video, audio: audio)
}

private extension ConnectionID {
	func containsAVDevice(id: String) -> Bool {
		videoDeviceID == id || audioDeviceID == id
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

/// Preserve native color precision when it can be delivered as uncompressed pixels.
/// Compressed device formats keep AVFoundation's default uncompressed output.
func preferredCapturePixelFormat(nativeFormat: OSType, supportedFormats: [OSType]) -> OSType? {
	supportedFormats.contains(nativeFormat) ? nativeFormat : nil
}
