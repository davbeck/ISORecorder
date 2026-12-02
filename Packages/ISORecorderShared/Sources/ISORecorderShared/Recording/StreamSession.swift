import ISORecorderProtocol

// import AsyncAlgorithms
import AudioToolbox
import AVFoundation
import CoreImage
import Dependencies
import Foundation
import IssueReporting
import Metal
import NDI
import Sharing
import Synchronization
import VideoToolbox

public actor StreamSession {
	@Dependency(\.continuousClock) private var clock

	let connectionID: ConnectionID
	let frameSource: any FrameSource

	private var activeItem: String = ""
	private var activeItemID: UUID?
	private var recordingInstant: RecordingInstant?
	private var canUseRecordingClock = true
	private var finalizationTime: CMTime?
	private var closingAudio: ClosingAudio?
	private var closingAudioTimeout: Task<Void, Never>?
	private var stopInstant: RecordingInstant?

	var videoEncodingConfig: VideoEncodingConfig

	var audioEncodingConfig: AudioEncodingConfig

	var recordingOutputMode: RecordingOutputMode

	var recordingDirectory: URL

	var info = StreamSessionInfo()
	private var lastAppendedVideoPresentationTime: CMTime?
	private var lastAppendedVideoEndTime: CMTime?
	private var lastAppendedAudioPresentationTime: CMTime?
	private var lastAppendedAudioEndTime: CMTime?
	private var receivedAudioSinceHealthCheck = false
	private var receivedVideoSinceHealthCheck = false
	private nonisolated let sourceDropAccumulator = SourceDropAccumulator()
	private var writerRetryTasks: [WriterRetryScope: Task<Void, Never>] = [:]
	private var recordingBoundaries: [UUID: RecordingBoundary] = [:]
	private var recordingBoundaryOrder: [UUID] = []
	private var latestRecordingBoundary: RecordingBoundary?
	private var readyRecordingBoundaries: [UUID: Bool] = [:]
	private var applyingRecordingBoundaryID: UUID?
	private var queueDrainContinuations: [UUID: CheckedContinuation<Bool, Never>] = [:]
	private var queueDrainTimeoutTasks: [UUID: Task<Void, Never>] = [:]
	private var reachedStopBoundary = false
	private var isDrainingForStop = false
	private var frameBoundaryDeliveryTask: Task<Void, Never>?
	private var frameBoundaryDeliveryGeneration = 0

	private var infoContinuations: [UUID: AsyncStream<StreamSessionInfo>.Continuation] = [:]

	private var lastVideoTime: CMTime {
		info.videoInfo?.lastTime ?? .zero
	}

	private var lastAudioTime: CMTime {
		info.audioInfo?.lastTime ?? .zero
	}

	private var lastCombinedTime: CMTime {
		max(lastVideoTime, lastAudioTime)
	}

	private var shouldUseCombinedWriter: Bool {
		recordingOutputMode == .combinedAudioVideo && frameSource.hasAudio && frameSource.hasVideo
	}

	init(
		connectionID: ConnectionID,
		frameSource: any FrameSource,
		activeItem: String,
		videoEncodingConfig: VideoEncodingConfig,
		audioEncodingConfig: AudioEncodingConfig,
		recordingOutputMode: RecordingOutputMode = .default,
		recordingDirectory: URL? = nil,
		activeItemID: UUID? = nil,
	) {
		@Shared(.configuration) var configuration

		self.connectionID = connectionID
		self.frameSource = frameSource
		self.activeItem = activeItem
		self.activeItemID = activeItemID

		self.videoEncodingConfig = videoEncodingConfig
		self.audioEncodingConfig = audioEncodingConfig
		self.recordingOutputMode = recordingOutputMode
		self.recordingDirectory = recordingDirectory ?? configuration.recordingDirectory
	}

	private enum Lifecycle {
		case stopped
		case running(Task<Void, Never>)
		case stopping(Task<Void, Never>)
	}

	private var lifecycle = Lifecycle.stopped

	private var healthTask: Task<Void, Never>? {
		didSet {
			oldValue?.cancel()
		}
	}

	static let sourceHealthCheckInterval: Duration = .seconds(3)
	static let writerRetryDelay: Duration = .seconds(1)
	static let stopDrainTimeout: Duration = .seconds(5)
	private static let timestampRewindThreshold = CMTime(seconds: 1, preferredTimescale: 600)

	private var nextWriterFinalizationID = 0
	private var writerFinalizationTasks: [Int: Task<Void, Never>] = [:]

	// MARK: - Info

	private func publishInfo() {
		for continuation in infoContinuations.values {
			continuation.yield(info)
		}
	}

	private func resetInfo() {
		cancelWriterRetries()
		let hasVideoGaps = info.hasVideoGaps
		let hasAudioGaps = info.hasAudioGaps
		let wasInterrupted = info.wasInterrupted
		let droppedVideoFrameCount = info.droppedVideoFrameCount
		let droppedAudioFrameCount = info.droppedAudioFrameCount
		let finalizationFailureCount = info.finalizationFailureCount
		info = .init()
		info.hasVideoGaps = hasVideoGaps
		info.hasAudioGaps = hasAudioGaps
		info.wasInterrupted = wasInterrupted
		info.droppedVideoFrameCount = droppedVideoFrameCount
		info.droppedAudioFrameCount = droppedAudioFrameCount
		info.finalizationFailureCount = finalizationFailureCount
		lastAppendedVideoPresentationTime = nil
		lastAppendedVideoEndTime = nil
		lastAppendedAudioPresentationTime = nil
		lastAppendedAudioEndTime = nil
		publishInfo()
	}

	private func didAppendAudio(at presentationTime: CMTime, through presentationEndTime: CMTime) {
		if let lastAppendedAudioPresentationTime, let lastAppendedAudioEndTime {
			if Self.hasMediaGap(
				previousPresentationTime: lastAppendedAudioPresentationTime,
				previousEndTime: lastAppendedAudioEndTime,
				nextPresentationTime: presentationTime,
			) {
				info.hasAudioGaps = true
			}
		}

		lastAppendedAudioPresentationTime = presentationTime
		lastAppendedAudioEndTime = presentationEndTime
		receivedAudioSinceHealthCheck = true
		info.updateAudio(at: presentationEndTime)
		publishInfo()
	}

	private func didAppendVideo(at presentationTime: CMTime, through presentationEndTime: CMTime) {
		if let lastAppendedVideoPresentationTime, let lastAppendedVideoEndTime {
			if Self.hasMediaGap(
				previousPresentationTime: lastAppendedVideoPresentationTime,
				previousEndTime: lastAppendedVideoEndTime,
				nextPresentationTime: presentationTime,
			) {
				info.hasVideoGaps = true
			}
		}

		lastAppendedVideoPresentationTime = presentationTime
		lastAppendedVideoEndTime = presentationEndTime
		receivedVideoSinceHealthCheck = true
		info.updateVideo(at: presentationEndTime)
		publishInfo()
	}

	private func shouldSkipIncomingAudioFrame(_ frame: PendingAudioFrame) async -> Bool {
		if await shouldSkipIncomingFrame(
			presentationTime: frame.presentationTime,
			lastPresentationTime: lastAppendedAudioPresentationTime,
			media: .audio,
		) { return true }
		if let startTime = sourceTime(for: recordingInstant), frame.presentationEndTime <= startTime {
			return true
		}
		return false
	}

	private func shouldSkipIncomingVideoFrame(at presentationTime: CMTime) async -> Bool {
		if await shouldSkipIncomingFrame(
			presentationTime: presentationTime,
			lastPresentationTime: lastAppendedVideoPresentationTime,
			media: .video,
		) { return true }
		if let startTime = sourceTime(for: recordingInstant), presentationTime < startTime {
			return true
		}
		return false
	}

	private func shouldSkipIncomingFrame(
		presentationTime: CMTime,
		lastPresentationTime: CMTime?,
		media: FrameSourceDrop.Media,
	) async -> Bool {
		guard let lastPresentationTime, presentationTime <= lastPresentationTime else { return false }

		if lastPresentationTime - presentationTime >= Self.timestampRewindThreshold {
			log.warning("Source \(media) timestamp restarted; rotating the recording")
			await rotateWriterSessions()
			info.wasInterrupted = true
			resetInfo()
			recordingInstant = nil
			// The restarted source timestamps no longer share the device/NDI clock.
			// Preserve its media without extrapolating from an unrelated clock.
			canUseRecordingClock = false
			return false
		}

		log.debug("\(media) frame timestamp did not increase, skipping")
		return true
	}

	nonisolated static func hasMediaGap(
		previousPresentationTime: CMTime,
		previousEndTime: CMTime,
		nextPresentationTime: CMTime,
	) -> Bool {
		guard previousPresentationTime.isNumeric,
		      previousEndTime.isNumeric,
		      nextPresentationTime.isNumeric,
		      nextPresentationTime.timescale > 0
		else { return false }

		let timestampTolerance = CMTime(value: 1, timescale: nextPresentationTime.timescale)
		let previousDuration = previousEndTime - previousPresentationTime
		let tolerance = previousDuration > timestampTolerance ? timestampTolerance : .zero
		return nextPresentationTime > previousEndTime + tolerance
	}

	private func didFailWriting(_ track: RecordingTrack) {
		info.wasInterrupted = true

		if shouldUseCombinedWriter {
			info.audioState = .failed
			info.videoState = .failed
		} else {
			switch track {
			case .audio:
				info.audioState = .failed
			case .video:
				info.videoState = .failed
			}
		}

		publishInfo()
	}

	private func registerInfo(id: UUID, continuation: AsyncStream<StreamSessionInfo>.Continuation) {
		self.infoContinuations[id] = continuation
		continuation.yield(info)
	}

	private func unregisterInfo(id: UUID) {
		self.infoContinuations[id] = nil
	}

	nonisolated var infoPublisher: AsyncStream<StreamSessionInfo> {
		let id = UUID()
		let (stream, continuation) = AsyncStream<StreamSessionInfo>.makeStream(bufferingPolicy: .bufferingNewest(1))

		Task { [self] in
			await registerInfo(id: id, continuation: continuation)
		}

		continuation.onTermination = { _ in
			Task { [self] in
				await unregisterInfo(id: id)
			}
		}

		return stream
	}

	// MARK: - Running

	func start(at instant: RecordingInstant? = nil) async {
		switch lifecycle {
		case .running:
			return
		case let .stopping(task):
			await task.value
			await start(at: instant)
		case .stopped:
			recordingInstant = instant
			canUseRecordingClock = true
			log.info("Stream session starting (source: \(connectionID), output mode: \(recordingOutputMode), directory: \(recordingDirectory.path(percentEncoded: false))")
			let healthTimer = clock.timer(interval: Self.sourceHealthCheckInterval)
			healthTask = Task { [weak self] in
				for await _ in healthTimer {
					guard let self else { return }
					await self.checkSourceHealth()
				}
			}

			await withCheckedContinuation { continuation in
				let task = Task(priority: .high) {
					await self.run(started: continuation)
				}
				lifecycle = .running(task)
			}
		}
	}

	func stop(at instant: RecordingInstant? = nil) async {
		switch lifecycle {
		case .stopped:
			healthTask = nil
			await waitForWriterFinalizations()
		case let .stopping(task):
			await task.value
		case let .running(runTask):
			stopInstant = instant
			healthTask = nil
			let stoppingTask = Task {
				_ = await self.drainFrameQueueBeforeStop()
				runTask.cancel()
				await runTask.value
				await self.completeStop()
			}
			lifecycle = .stopping(stoppingTask)
			await stoppingTask.value
		}
	}

	private func completeStop() async {
		for task in queueDrainTimeoutTasks.values {
			task.cancel()
		}
		queueDrainTimeoutTasks.removeAll()
		await applyAccumulatedSourceDrops(includeAllBoundaries: true)
		for id in recordingBoundaryOrder {
			await applyRecordingBoundary(id: id, wasDropped: true)
		}
		cancelWriterRetries()
		finishClosingAudio()
		await drainPendingCombinedFrames()
		finalizationTime = sourceTime(for: stopInstant) ?? lastCombinedTime
		closeCurrentWriterSessions()
		finalizationTime = nil
		await waitForWriterFinalizations()
		isDrainingForStop = false
		reachedStopBoundary = false
		lifecycle = .stopped
		log.info("Stream session stopped (source: \(connectionID), finalization failures: \(info.finalizationFailureCount), interrupted: \(info.wasInterrupted), dropped audio/video: \(info.droppedAudioFrameCount)/\(info.droppedVideoFrameCount), audio/video gaps: \(info.hasAudioGaps)/\(info.hasVideoGaps))")
	}

	private func drainFrameQueueBeforeStop() async -> Bool {
		isDrainingForStop = true
		cancelWriterRetries()

		let id = UUID()
		let clock = clock
		return await withCheckedContinuation { continuation in
			queueDrainContinuations[id] = continuation
			queueDrainTimeoutTasks[id] = Task {
				do {
					try await clock.sleep(for: Self.stopDrainTimeout)
				} catch {
					return
				}
				self.frameQueueDrainTimedOut(id: id)
			}
			Task {
				await self.deliverFrameBoundary(id: id)
			}
		}
	}

	private func frameQueueDrainTimedOut(id: UUID) {
		guard let continuation = queueDrainContinuations.removeValue(forKey: id) else { return }
		queueDrainTimeoutTasks[id] = nil
		info.wasInterrupted = true
		publishInfo()
		log.warning("Timed out draining accepted frames before stopping; cancelling the encoder")
		continuation.resume(returning: false)
	}

	private func checkSourceHealth() async {
		await applyAccumulatedSourceDrops()
		var didChange = false

		if frameSource.hasAudio {
			if receivedAudioSinceHealthCheck {
				receivedAudioSinceHealthCheck = false
			} else if info.audioState != .failed {
				info.audioState = .failed
				info.wasInterrupted = true
				didChange = true
			}
		}

		if frameSource.hasVideo {
			if receivedVideoSinceHealthCheck {
				receivedVideoSinceHealthCheck = false
			} else if info.videoState != .failed {
				info.videoState = .failed
				info.wasInterrupted = true
				didChange = true
			}
		}

		if didChange {
			publishInfo()
			log.warning("Source health check failed (source: \(connectionID), audio: \(info.audioState), video: \(info.videoState))")
		}
	}

	func update(
		activeItem: String,
		videoEncodingConfig: VideoEncodingConfig,
		audioEncodingConfig: AudioEncodingConfig,
		recordingOutputMode: RecordingOutputMode,
		recordingDirectory: URL,
		activeItemID: UUID? = nil,
		at instant: RecordingInstant? = nil,
	) async {
		if case .stopping = lifecycle { return }

		let currentActiveItemID = latestRecordingBoundary?.activeItemID ?? self.activeItemID
		let currentVideoEncodingConfig = latestRecordingBoundary?.videoEncodingConfig ?? self.videoEncodingConfig
		let currentAudioEncodingConfig = latestRecordingBoundary?.audioEncodingConfig ?? self.audioEncodingConfig
		let currentRecordingOutputMode = latestRecordingBoundary?.recordingOutputMode ?? self.recordingOutputMode
		let currentRecordingDirectory = latestRecordingBoundary?.recordingDirectory ?? self.recordingDirectory
		let shouldRotate = currentActiveItemID != activeItemID ||
			currentVideoEncodingConfig != videoEncodingConfig ||
			currentAudioEncodingConfig != audioEncodingConfig ||
			currentRecordingOutputMode != recordingOutputMode ||
			currentRecordingDirectory != recordingDirectory
		if shouldRotate {
			await enqueueRecordingBoundary(
				RecordingBoundary(
					instant: instant,
					activeItem: activeItem,
					activeItemID: activeItemID,
					videoEncodingConfig: videoEncodingConfig,
					audioEncodingConfig: audioEncodingConfig,
					recordingOutputMode: recordingOutputMode,
					recordingDirectory: recordingDirectory,
				),
			)
			return
		}

		if var boundary = latestRecordingBoundary {
			boundary.activeItem = activeItem
			latestRecordingBoundary = boundary
			recordingBoundaries[boundary.id] = boundary
		} else {
			self.activeItem = activeItem
		}
	}

	func chop(at instant: RecordingInstant? = nil) async {
		if case .stopping = lifecycle { return }

		let boundary = latestRecordingBoundary ?? RecordingBoundary(
			activeItem: activeItem,
			activeItemID: activeItemID,
			videoEncodingConfig: videoEncodingConfig,
			audioEncodingConfig: audioEncodingConfig,
			recordingOutputMode: recordingOutputMode,
			recordingDirectory: recordingDirectory,
		)
		await enqueueRecordingBoundary(boundary.withNewID(at: instant))
	}

	private func enqueueRecordingBoundary(_ boundary: RecordingBoundary) async {
		recordingBoundaries[boundary.id] = boundary
		recordingBoundaryOrder.append(boundary.id)
		latestRecordingBoundary = boundary

		if case .running = lifecycle {
			await deliverFrameBoundary(id: boundary.id)
			return
		}

		await applyRecordingBoundary(id: boundary.id, wasDropped: false)
	}

	private func deliverFrameBoundary(id: UUID) async {
		let previousTask = frameBoundaryDeliveryTask
		frameBoundaryDeliveryGeneration += 1
		let generation = frameBoundaryDeliveryGeneration
		let task = Task { [frameSource] in
			await previousTask?.value
			if await !(frameSource.enqueueBoundary(id: id)) {
				await self.applyFrameBoundary(id: id, wasDropped: false)
			}
		}
		frameBoundaryDeliveryTask = task
		await task.value
		if frameBoundaryDeliveryGeneration == generation {
			frameBoundaryDeliveryTask = nil
		}
	}

	private func applyRecordingBoundary(id: UUID, wasDropped: Bool) async {
		guard recordingBoundaries[id] != nil else { return }
		readyRecordingBoundaries[id] = (readyRecordingBoundaries[id] ?? false) || wasDropped
		guard applyingRecordingBoundaryID == nil else { return }

		while let nextID = recordingBoundaryOrder.first,
		      let nextWasDropped = readyRecordingBoundaries.removeValue(forKey: nextID)
		{
			applyingRecordingBoundaryID = nextID
			let cut = sourceTime(for: recordingBoundaries[nextID]?.instant)
			let remainingAudio = await rotateWriterSessions(endingAt: cut)
			guard let boundary = recordingBoundaries.removeValue(forKey: nextID) else {
				applyingRecordingBoundaryID = nil
				continue
			}
			recordingBoundaryOrder.removeFirst()

			recordingInstant = boundary.instant
			activeItem = boundary.activeItem
			activeItemID = boundary.activeItemID
			videoEncodingConfig = boundary.videoEncodingConfig
			audioEncodingConfig = boundary.audioEncodingConfig
			recordingOutputMode = boundary.recordingOutputMode
			recordingDirectory = boundary.recordingDirectory
			if latestRecordingBoundary?.id == nextID {
				latestRecordingBoundary = nil
			}
			resetInfo()
			for frame in remainingAudio {
				await recordAudio(frame)
			}
			if nextWasDropped {
				info.wasInterrupted = true
				publishInfo()
			}
			applyingRecordingBoundaryID = nil
		}
	}

	private func applyFrameBoundary(id: UUID, wasDropped: Bool) async {
		if let continuation = queueDrainContinuations.removeValue(forKey: id) {
			queueDrainTimeoutTasks.removeValue(forKey: id)?.cancel()
			reachedStopBoundary = true
			continuation.resume(returning: true)
			return
		}

		await applyRecordingBoundary(id: id, wasDropped: wasDropped)
	}

	private func writerRetryScope(for track: RecordingTrack) -> WriterRetryScope {
		if shouldUseCombinedWriter {
			return .combined
		}

		switch track {
		case .audio:
			return .audio
		case .video:
			return .video
		}
	}

	private func waitForWriterRetry(_ track: RecordingTrack) async -> Bool {
		while let retryTask = writerRetryTasks[writerRetryScope(for: track)] {
			await withTaskCancellationHandler {
				await retryTask.value
			} onCancel: {
				retryTask.cancel()
			}
			if Task.isCancelled {
				return false
			}
		}
		return true
	}

	private func beginWriterRetry(for track: RecordingTrack) {
		guard !isDrainingForStop else { return }
		let scope = writerRetryScope(for: track)
		guard writerRetryTasks[scope] == nil else { return }

		let clock = clock
		writerRetryTasks[scope] = Task { [weak self] in
			do {
				try await clock.sleep(for: Self.writerRetryDelay)
			} catch {
				return
			}
			await self?.writerRetryDidComplete(scope)
		}
	}

	private func writerRetryDidComplete(_ scope: WriterRetryScope) {
		writerRetryTasks[scope] = nil
	}

	private func cancelWriterRetries() {
		for task in writerRetryTasks.values {
			task.cancel()
		}
		writerRetryTasks.removeAll()
	}

	private var audioWriterSession: AudioWriterSession? {
		didSet {
			guard oldValue !== audioWriterSession, let oldValue else { return }
			beginFinalizing(oldValue, at: finalizationTime ?? lastAudioTime)
		}
	}

	private var videoWriterSession: VideoWriterSession? {
		didSet {
			guard oldValue !== videoWriterSession, let oldValue else { return }
			beginFinalizing(oldValue, at: finalizationTime ?? lastVideoTime)
		}
	}

	private var combinedWriterSession: CombinedWriterSession? {
		didSet {
			guard oldValue !== combinedWriterSession, let oldValue else { return }
			beginFinalizing(oldValue, at: finalizationTime ?? lastCombinedTime)
		}
	}

	private func beginFinalizing(_ writerSession: WriterSession, at endTime: CMTime, audioTail: [CMSampleBuffer] = []) {
		guard closingAudio?.writer !== writerSession else { return }
		let id = nextWriterFinalizationID
		nextWriterFinalizationID += 1

		let task = Task {
			do {
				if let writer = writerSession as? any AudioWriting {
					for buffer in audioTail {
						try await writer.appendAudio(buffer)
					}
				}
				try await writerSession.finish(at: endTime)
				log.info("Finalized recording: \(writerSession.outputURL.path(percentEncoded: false))")
			} catch {
				log.error("Failed to finalize recording at \(writerSession.outputURL.path(percentEncoded: false))", error)
				self.didFailFinalizing(writerSession)
			}
			self.writerFinalizationDidComplete(id: id)
		}
		writerFinalizationTasks[id] = task
	}

	private func didFailFinalizing(_ writerSession: WriterSession) {
		info.wasInterrupted = true
		info.finalizationFailureCount += 1
		switch writerSession {
		case is CombinedWriterSession:
			info.audioState = .failed
			info.videoState = .failed
		case is AudioWriterSession:
			info.audioState = .failed
		case is VideoWriterSession:
			info.videoState = .failed
		default:
			break
		}
		publishInfo()
	}

	private func writerFinalizationDidComplete(id: Int) {
		writerFinalizationTasks[id] = nil
	}

	private func waitForWriterFinalizations() async {
		while let task = writerFinalizationTasks.values.first {
			await task.value
		}
	}

	private func closeCurrentWriterSessions() {
		audioWriterSession = nil
		videoWriterSession = nil
		combinedWriterSession = nil
		pendingCombinedAudioFrames.removeAll()
		pendingCombinedVideoFrames.removeAll()
	}

	@discardableResult
	private func rotateWriterSessions(endingAt cut: CMTime? = nil) async -> [PendingAudioFrame] {
		cancelWriterRetries()
		await drainPendingCombinedFrames()
		finishClosingAudio()
		var remainingAudio: [PendingAudioFrame] = []
		if let cut, let writer = (audioWriterSession as (any AudioWriting)?) ?? combinedWriterSession {
			if let lastAppendedAudioEndTime, lastAppendedAudioEndTime < cut {
				// Video can switch immediately while audio for the outgoing file is in transit.
				let closing = ClosingAudio(writer: writer, endTime: cut)
				closingAudio = closing
				let clock = clock
				let id = closing.id
				closingAudioTimeout = Task { [weak self] in
					do { try await clock.sleep(for: Self.stopDrainTimeout) } catch { return }
					await self?.finishClosingAudio(id: id)
				}
			} else {
				do {
					remainingAudio = try writer.bufferedAudio.compactMap { packet in
						try packet.audioSamples(startingAt: cut).map {
							PendingAudioFrame($0, sampleRate: writer.sampleRate, numberOfChannels: writer.numberOfChannels)
						}
					}
				} catch {
					log.error("Failed to split audio at a recording boundary", error)
					recordDroppedFrame(media: .audio)
				}
			}
		}
		finalizationTime = cut
		closeCurrentWriterSessions()
		finalizationTime = nil
		return remainingAudio
	}

	private func finishClosingAudio(id: UUID? = nil) {
		guard let closingAudio, id == nil || closingAudio.id == id else { return }
		self.closingAudio = nil
		closingAudioTimeout?.cancel()
		closingAudioTimeout = nil
		beginFinalizing(closingAudio.writer, at: closingAudio.endTime, audioTail: closingAudio.buffers)
	}

	private func receiveAudio(_ frame: PendingAudioFrame) async throws {
		var incoming = frame
		if let closingAudio {
			let cut = closingAudio.endTime
			if frame.presentationTime < cut,
			   closingAudio.writer.sampleRate == frame.sampleRate,
			   closingAudio.writer.numberOfChannels == frame.numberOfChannels,
			   let prefix = try frame.sampleBuffer.audioSamples(endingAt: cut)
			{
				closingAudio.buffers.append(prefix)
			}
			if frame.presentationEndTime >= cut || closingAudio.buffers.count >= Self.maximumPendingCombinedAudioFrames {
				finishClosingAudio()
			}
			guard let suffix = try frame.sampleBuffer.audioSamples(startingAt: cut) else { return }
			incoming = PendingAudioFrame(suffix, sampleRate: frame.sampleRate, numberOfChannels: frame.numberOfChannels)
		}

		await recordAudio(incoming)
	}

	private func drainPendingCombinedFrames() async {
		guard shouldUseCombinedWriter,
		      !pendingCombinedAudioFrames.isEmpty || !pendingCombinedVideoFrames.isEmpty
		else { return }

		let failedTrack: RecordingTrack = pendingCombinedVideoFrames.isEmpty ? .audio : .video
		do {
			try await startCombinedWriterIfPossible()
			try await startAudioFallbackIfNeeded(force: true)
			try await startVideoFallbackIfNeeded(force: true)
		} catch {
			log.error("Failed to preserve pending media while closing a recording", error)
			didFailWriting(failedTrack)
			resetCombinedWriterAfterFailure(failedTrack: failedTrack)
		}
	}

	private var pendingCombinedAudioFrames: [PendingAudioFrame] = []
	private var pendingCombinedVideoFrames: [PendingVideoFrame] = []
	var pendingCombinedFrameCounts: (audio: Int, video: Int) {
		(pendingCombinedAudioFrames.count, pendingCombinedVideoFrames.count)
	}

	// A device can advertise both tracks while temporarily delivering only one.
	// Keep a short startup window without retaining sample buffers indefinitely.
	private static let maximumPendingCombinedAudioFrames = 250
	private static let maximumPendingCombinedVideoFrames = 120
	private static let combinedTrackStartupWindow = CMTime(seconds: 1, preferredTimescale: 600)

	private func writerStartTime(for time: CMTime, track: RecordingTrack) -> CMTime {
		let hasStarted = track == .audio ? info.audioInfo != nil : info.videoInfo != nil
		return hasStarted ? time : sourceTime(for: recordingInstant) ?? time
	}

	private func sourceTime(for instant: RecordingInstant?) -> CMTime? {
		guard canUseRecordingClock, let instant else { return nil }
		return frameSource.presentationTime(forHostTime: instant.hostTime)
			?? instant.presentationTime(for: connectionID)
	}

	private func writerDate(for track: RecordingTrack) -> Date? {
		let hasStarted = track == .audio ? info.audioInfo != nil : info.videoInfo != nil
		return hasStarted ? nil : recordingInstant?.date
	}

	private func run(started: CheckedContinuation<Void, Never>) async {
		var started: CheckedContinuation<Void, Never>? = started
		defer {
			started?.resume()
		}

		while !Task.isCancelled {
			let accumulator = sourceDropAccumulator
			let frames = await frameSource.frames(
				bufferingPolicy: .recording,
				onDrop: { drop in accumulator.record(drop) },
			)

			started?.resume()
			started = nil

			for await delivery in frames {
				await frameSource.synchronizeFrameDelivery()
				await applyAccumulatedSourceDrops(boundariesThrough: delivery.sequence)
				if reachedStopBoundary {
					return
				}
				let frame = delivery.frame
				switch frame {
				case let .audio(frame):
					do {
						guard let sampleBuffer = frame.sampleBuffer else {
							log.error("Could not create an audio sample buffer; dropping the frame")
							recordDroppedFrame(media: .audio)
							continue
						}

						let pendingFrame = PendingAudioFrame(sampleBuffer, sampleRate: frame.sampleRate, numberOfChannels: frame.numberOfChannels)
						try await receiveAudio(pendingFrame)
					} catch {
						log.error("Failed to route audio at a recording boundary", error)
						recordDroppedFrame(media: .audio)
					}
				case let .video(frame):
					if frame.resolution.height > 0 { info.videoAspectRatio = frame.resolution.width / frame.resolution.height }
					do {
						guard await waitForWriterRetry(.video) else { return }

						let presentationTime = frame.presentationTime
						let presentationEndTime = presentationTime + frame.duration

						if await shouldSkipIncomingVideoFrame(at: presentationTime) {
							continue
						}

						guard let sampleBuffer = frame.sampleBuffer else {
							log.error("Could not create a video sample buffer; dropping the frame")
							recordDroppedFrame(media: .video)
							continue
						}

						if shouldUseCombinedWriter {
							try await appendCombinedVideo(
								PendingVideoFrame(
									sampleBuffer: sampleBuffer,
									presentationTime: presentationTime,
									presentationEndTime: presentationEndTime,
									size: frame.resolution,
								),
							)
							continue
						}

						let writerSession: VideoWriterSession
						if let existing = videoWriterSession, existing.isValid(for: presentationTime), existing.size == frame.resolution {
							writerSession = existing
						} else {
							writerSession = try VideoWriterSession(
								startTime: writerStartTime(for: presentationTime, track: .video),
								name: activeItem,
								size: frame.resolution,
								expectedFrameRate: frameRate(for: frame.duration),
								encodingConfig: videoEncodingConfig,
								recordingDirectory: recordingDirectory,
								recordingDate: writerDate(for: .video),
							)
							videoWriterSession = writerSession

							self.info.startVideo(at: writerSession.startTime)
						}

						try await writerSession.appendVideo(sampleBuffer)
						didAppendVideo(at: presentationTime, through: presentationEndTime)
					} catch is CancellationError {
						return
					} catch {
						log.error(error)
						beginWriterRetry(for: .video)
						didFailWriting(.video)
						videoWriterSession = nil
						resetCombinedWriterAfterFailure(failedTrack: .video)
					}
				case let .boundary(id):
					await applyFrameBoundary(id: id, wasDropped: false)
					if reachedStopBoundary {
						return
					}
				}
			}

			await frameSource.synchronizeFrameDelivery()
			await applyAccumulatedSourceDrops(includeAllBoundaries: true)
			publishInfo()
		}
	}

	private func recordAudio(_ frame: PendingAudioFrame) async {
		do {
			guard await waitForWriterRetry(.audio) else { return }
			if await shouldSkipIncomingAudioFrame(frame) {
				return
			}

			if shouldUseCombinedWriter {
				try await appendCombinedAudio(frame)
				return
			}

			let writerSession: AudioWriterSession
			if let existing = audioWriterSession, existing.isValid(for: frame.presentationTime), existing.sampleRate == frame.sampleRate, existing.numberOfChannels == frame.numberOfChannels {
				writerSession = existing
			} else {
				writerSession = try AudioWriterSession(
					startTime: writerStartTime(for: frame.presentationTime, track: .audio),
					name: activeItem,
					sampleRate: frame.sampleRate,
					numberOfChannels: frame.numberOfChannels,
					encodingConfig: audioEncodingConfig,
					recordingDirectory: recordingDirectory,
					recordingDate: writerDate(for: .audio),
				)
				audioWriterSession = writerSession

				self.info.startAudio(at: writerSession.startTime)
			}

			try await writerSession.appendAudio(frame.sampleBuffer)
			didAppendAudio(at: frame.presentationTime, through: frame.presentationEndTime)
		} catch is CancellationError {
			return
		} catch {
			log.error(error)
			beginWriterRetry(for: .audio)
			didFailWriting(.audio)
			audioWriterSession = nil
			resetCombinedWriterAfterFailure(failedTrack: .audio)
		}
	}

	private func applyAccumulatedSourceDrops(
		boundariesThrough sequence: UInt64? = nil,
		includeAllBoundaries: Bool = false,
	) async {
		let counts = sourceDropAccumulator.take(
			boundariesThrough: sequence,
			includeAllBoundaries: includeAllBoundaries,
		)
		guard counts.audio > 0 || counts.video > 0 || !counts.boundaries.isEmpty else { return }

		for boundary in counts.boundaries {
			await applyFrameBoundary(id: boundary.id, wasDropped: true)
		}

		if counts.audio > 0 {
			info.droppedAudioFrameCount += counts.audio
			info.hasAudioGaps = true
		}
		if counts.video > 0 {
			info.droppedVideoFrameCount += counts.video
			info.hasVideoGaps = true
		}
		info.wasInterrupted = true
		publishInfo()
	}

	private func recordDroppedFrame(media: FrameSourceDrop.Media) {
		recordDroppedFrames(media: media, count: 1)
	}

	private func recordDroppedFrames(media: FrameSourceDrop.Media, count: Int) {
		guard count > 0 else { return }
		switch media {
		case .audio:
			info.droppedAudioFrameCount += count
			info.hasAudioGaps = true
		case .video:
			info.droppedVideoFrameCount += count
			info.hasVideoGaps = true
		case .boundary:
			return
		}
		info.wasInterrupted = true
		publishInfo()
	}

	private func appendCombinedAudio(_ frame: PendingAudioFrame) async throws {
		if shouldSkipAudioFrame(frame) {
			return
		}

		if let existing = audioWriterSession {
			let writerSession: AudioWriterSession
			if existing.isValid(for: frame.presentationTime),
			   existing.sampleRate == frame.sampleRate,
			   existing.numberOfChannels == frame.numberOfChannels
			{
				writerSession = existing
			} else {
				writerSession = try AudioWriterSession(
					startTime: writerStartTime(for: frame.presentationTime, track: .audio),
					name: activeItem,
					sampleRate: frame.sampleRate,
					numberOfChannels: frame.numberOfChannels,
					encodingConfig: audioEncodingConfig,
					recordingDirectory: recordingDirectory,
					recordingDate: writerDate(for: .audio),
				)
				audioWriterSession = writerSession
				info.startAudio(at: writerSession.startTime)
			}

			try await writerSession.appendAudio(frame.sampleBuffer)
			didAppendAudio(at: frame.presentationTime, through: frame.presentationEndTime)
			return
		}

		// The other track has returned after a degraded video-only interval.
		// Finalize that file and hold this frame for the next combined writer.
		if videoWriterSession != nil {
			videoWriterSession = nil
		}

		if let existing = combinedWriterSession,
		   existing.isValid(for: frame.presentationTime),
		   existing.canAppendAudio(sampleRate: frame.sampleRate, numberOfChannels: frame.numberOfChannels)
		{
			try await existing.appendAudio(frame.sampleBuffer)
			didAppendAudio(at: frame.presentationTime, through: frame.presentationEndTime)
			return
		}

		if combinedWriterSession != nil {
			combinedWriterSession = nil
		}

		enqueuePendingCombinedAudio(frame)
		try await startCombinedWriterIfPossible()
		try await startAudioFallbackIfNeeded()
	}

	private func appendCombinedVideo(_ frame: PendingVideoFrame) async throws {
		if let lastAppendedVideoPresentationTime, frame.presentationTime <= lastAppendedVideoPresentationTime {
			log.debug("video frame too soon, skipping")
			return
		}

		if let existing = videoWriterSession {
			let writerSession: VideoWriterSession
			if existing.isValid(for: frame.presentationTime), existing.size == frame.size {
				writerSession = existing
			} else {
				writerSession = try VideoWriterSession(
					startTime: writerStartTime(for: frame.presentationTime, track: .video),
					name: activeItem,
					size: frame.size,
					expectedFrameRate: frameRate(for: frame.presentationEndTime - frame.presentationTime),
					encodingConfig: videoEncodingConfig,
					recordingDirectory: recordingDirectory,
					recordingDate: writerDate(for: .video),
				)
				videoWriterSession = writerSession
				info.startVideo(at: writerSession.startTime)
			}

			try await writerSession.appendVideo(frame.sampleBuffer)
			didAppendVideo(at: frame.presentationTime, through: frame.presentationEndTime)
			return
		}

		// The other track has returned after a degraded audio-only interval.
		// Finalize that file and hold this frame for the next combined writer.
		if audioWriterSession != nil {
			audioWriterSession = nil
		}

		if let existing = combinedWriterSession,
		   existing.isValid(for: frame.presentationTime),
		   existing.size == frame.size
		{
			try await existing.appendVideo(frame.sampleBuffer)
			didAppendVideo(at: frame.presentationTime, through: frame.presentationEndTime)
			return
		}

		if combinedWriterSession != nil {
			combinedWriterSession = nil
		}

		enqueuePendingCombinedVideo(frame)
		try await startCombinedWriterIfPossible()
		try await startVideoFallbackIfNeeded()
	}

	private func enqueuePendingCombinedAudio(_ frame: PendingAudioFrame) {
		pendingCombinedAudioFrames.append(frame)
		let overflow = pendingCombinedAudioFrames.count - Self.maximumPendingCombinedAudioFrames
		if overflow > 0 {
			pendingCombinedAudioFrames.removeFirst(overflow)
			recordDroppedFrames(media: .audio, count: overflow)
		}
	}

	private func enqueuePendingCombinedVideo(_ frame: PendingVideoFrame) {
		pendingCombinedVideoFrames.append(frame)
		let overflow = pendingCombinedVideoFrames.count - Self.maximumPendingCombinedVideoFrames
		if overflow > 0 {
			pendingCombinedVideoFrames.removeFirst(overflow)
			recordDroppedFrames(media: .video, count: overflow)
		}
	}

	private func resetCombinedWriterAfterFailure(failedTrack: RecordingTrack) {
		let pendingAudioCount = pendingCombinedAudioFrames.count
		let pendingVideoCount = pendingCombinedVideoFrames.count
		if shouldUseCombinedWriter {
			recordDroppedFrames(
				media: .audio,
				count: pendingAudioCount == 0 && failedTrack == .audio ? 1 : pendingAudioCount,
			)
			recordDroppedFrames(
				media: .video,
				count: pendingVideoCount == 0 && failedTrack == .video ? 1 : pendingVideoCount,
			)
		} else {
			recordDroppedFrame(media: failedTrack.dropMedia)
		}

		combinedWriterSession = nil
		pendingCombinedAudioFrames.removeAll()
		pendingCombinedVideoFrames.removeAll()
	}

	private func startCombinedWriterIfPossible() async throws {
		guard combinedWriterSession == nil,
		      let firstAudioFrame = pendingCombinedAudioFrames.first,
		      let firstVideoFrame = pendingCombinedVideoFrames.first
		else { return }

		let startTime = writerStartTime(for: min(firstAudioFrame.presentationTime, firstVideoFrame.presentationTime), track: .video)
		let writerSession = try CombinedWriterSession(
			startTime: startTime,
			name: activeItem,
			size: firstVideoFrame.size,
			expectedFrameRate: frameRate(for: firstVideoFrame.presentationEndTime - firstVideoFrame.presentationTime),
			videoEncodingConfig: videoEncodingConfig,
			sampleRate: firstAudioFrame.sampleRate,
			numberOfChannels: firstAudioFrame.numberOfChannels,
			audioEncodingConfig: audioEncodingConfig,
			recordingDirectory: recordingDirectory,
			recordingDate: writerDate(for: .video),
		)
		combinedWriterSession = writerSession

		info.startVideo(at: writerSession.startTime)
		info.startAudio(at: writerSession.startTime)

		for audioFrame in pendingCombinedAudioFrames {
			if shouldSkipAudioFrame(audioFrame) {
				continue
			}

			guard writerSession.canAppendAudio(sampleRate: audioFrame.sampleRate, numberOfChannels: audioFrame.numberOfChannels) else {
				recordDroppedFrame(media: .audio)
				continue
			}
			try await writerSession.appendAudio(audioFrame.sampleBuffer)
			didAppendAudio(at: audioFrame.presentationTime, through: audioFrame.presentationEndTime)
		}

		for videoFrame in pendingCombinedVideoFrames {
			guard writerSession.size == videoFrame.size else {
				recordDroppedFrame(media: .video)
				continue
			}
			try await writerSession.appendVideo(videoFrame.sampleBuffer)
			didAppendVideo(at: videoFrame.presentationTime, through: videoFrame.presentationEndTime)
		}

		pendingCombinedAudioFrames.removeAll()
		pendingCombinedVideoFrames.removeAll()
	}

	private func startAudioFallbackIfNeeded(force: Bool = false) async throws {
		guard combinedWriterSession == nil,
		      audioWriterSession == nil,
		      pendingCombinedVideoFrames.isEmpty,
		      let firstFrame = pendingCombinedAudioFrames.first,
		      let lastFrame = pendingCombinedAudioFrames.last,
		      force || lastFrame.presentationEndTime - firstFrame.presentationTime >= Self.combinedTrackStartupWindow
		else { return }

		let writerSession = try AudioWriterSession(
			startTime: writerStartTime(for: firstFrame.presentationTime, track: .audio),
			name: activeItem,
			sampleRate: firstFrame.sampleRate,
			numberOfChannels: firstFrame.numberOfChannels,
			encodingConfig: audioEncodingConfig,
			recordingDirectory: recordingDirectory,
			recordingDate: writerDate(for: .audio),
		)
		audioWriterSession = writerSession
		info.startAudio(at: writerSession.startTime)
		info.videoState = .failed
		info.wasInterrupted = true

		for audioFrame in pendingCombinedAudioFrames {
			if shouldSkipAudioFrame(audioFrame) {
				continue
			}
			guard writerSession.sampleRate == audioFrame.sampleRate,
			      writerSession.numberOfChannels == audioFrame.numberOfChannels
			else {
				recordDroppedFrame(media: .audio)
				continue
			}
			try await writerSession.appendAudio(audioFrame.sampleBuffer)
			didAppendAudio(at: audioFrame.presentationTime, through: audioFrame.presentationEndTime)
		}

		pendingCombinedAudioFrames.removeAll()
	}

	private func startVideoFallbackIfNeeded(force: Bool = false) async throws {
		guard combinedWriterSession == nil,
		      videoWriterSession == nil,
		      pendingCombinedAudioFrames.isEmpty,
		      let firstFrame = pendingCombinedVideoFrames.first,
		      let lastFrame = pendingCombinedVideoFrames.last,
		      force || lastFrame.presentationEndTime - firstFrame.presentationTime >= Self.combinedTrackStartupWindow
		else { return }

		let writerSession = try VideoWriterSession(
			startTime: writerStartTime(for: firstFrame.presentationTime, track: .video),
			name: activeItem,
			size: firstFrame.size,
			expectedFrameRate: frameRate(for: firstFrame.presentationEndTime - firstFrame.presentationTime),
			encodingConfig: videoEncodingConfig,
			recordingDirectory: recordingDirectory,
			recordingDate: writerDate(for: .video),
		)
		videoWriterSession = writerSession
		info.startVideo(at: writerSession.startTime)
		info.audioState = .failed
		info.wasInterrupted = true

		for videoFrame in pendingCombinedVideoFrames {
			guard writerSession.size == videoFrame.size else {
				recordDroppedFrame(media: .video)
				continue
			}
			try await writerSession.appendVideo(videoFrame.sampleBuffer)
			didAppendVideo(at: videoFrame.presentationTime, through: videoFrame.presentationEndTime)
		}

		pendingCombinedVideoFrames.removeAll()
	}

	private func shouldSkipAudioFrame(_ frame: PendingAudioFrame) -> Bool {
		guard let lastAppendedAudioPresentationTime,
		      frame.presentationTime <= lastAppendedAudioPresentationTime
		else { return false }

		log.debug("audio frame non-increasing, skipping (pts: \(frame.presentationTime.seconds), previous pts: \(lastAppendedAudioPresentationTime.seconds), previous end: \(lastAudioTime.seconds))")
		return true
	}
}

private func frameRate(for frameDuration: CMTime) -> Double? {
	let seconds = frameDuration.seconds
	guard seconds.isFinite, seconds > 0 else { return nil }
	return 1 / seconds
}

private enum RecordingTrack: Equatable {
	case audio
	case video

	var dropMedia: FrameSourceDrop.Media {
		switch self {
		case .audio:
			return .audio
		case .video:
			return .video
		}
	}
}

private enum WriterRetryScope: Hashable {
	case audio
	case video
	case combined
}

private final class SourceDropAccumulator: Sendable {
	struct Boundary: Sendable {
		var id: UUID
		var replacementSequence: UInt64?
	}

	struct Counts: Sendable {
		var audio = 0
		var video = 0
		var boundaries: [Boundary] = []
	}

	private let counts = Mutex(Counts())

	func record(_ drop: FrameSourceDrop) {
		counts.withLock { counts in
			switch drop.media {
			case .audio:
				counts.audio += 1
			case .video:
				counts.video += 1
			case let .boundary(id):
				counts.boundaries.append(Boundary(
					id: id,
					replacementSequence: drop.replacementSequence,
				))
			}
		}
	}

	func take(
		boundariesThrough sequence: UInt64?,
		includeAllBoundaries: Bool,
	) -> Counts {
		counts.withLock { counts in
			var result = Counts(audio: counts.audio, video: counts.video)
			counts.audio = 0
			counts.video = 0

			if includeAllBoundaries {
				result.boundaries = counts.boundaries
				counts.boundaries.removeAll()
			} else if let sequence {
				let pending = counts.boundaries
				counts.boundaries.removeAll(keepingCapacity: true)
				for boundary in pending {
					if boundary.replacementSequence.map({ $0 <= sequence }) ?? true {
						result.boundaries.append(boundary)
					} else {
						counts.boundaries.append(boundary)
					}
				}
			}
			return result
		}
	}
}

private struct RecordingBoundary {
	var id = UUID()
	var instant: RecordingInstant?
	var activeItem: String
	var activeItemID: UUID?
	var videoEncodingConfig: VideoEncodingConfig
	var audioEncodingConfig: AudioEncodingConfig
	var recordingOutputMode: RecordingOutputMode
	var recordingDirectory: URL

	func withNewID(at instant: RecordingInstant?) -> Self {
		var copy = self
		copy.id = UUID()
		copy.instant = instant
		return copy
	}
}

private struct PendingAudioFrame {
	var sampleBuffer: CMSampleBuffer
	var presentationTime: CMTime
	var presentationEndTime: CMTime
	var sampleRate: Int
	var numberOfChannels: Int

	init(_ buffer: CMSampleBuffer, sampleRate: Int, numberOfChannels: Int) {
		self.sampleBuffer = buffer
		self.presentationTime = buffer.outputPresentationTimeStamp
		self.presentationEndTime = buffer.outputPresentationTimeStamp + buffer.outputDuration
		self.sampleRate = sampleRate
		self.numberOfChannels = numberOfChannels
	}
}

private protocol AudioWriting: WriterSession {
	var sampleRate: Int { get }
	var numberOfChannels: Int { get }
	func appendAudio(_ sampleBuffer: CMSampleBuffer) async throws
}

private final class ClosingAudio {
	let id = UUID()
	let writer: any AudioWriting
	let endTime: CMTime
	var buffers: [CMSampleBuffer] = []

	init(writer: any AudioWriting, endTime: CMTime) {
		self.writer = writer
		self.endTime = endTime
	}
}

private struct PendingVideoFrame {
	var sampleBuffer: CMSampleBuffer
	var presentationTime: CMTime
	var presentationEndTime: CMTime
	var size: CGSize
}

class WriterSession {
	enum Error: Swift.Error {
		case inputBackpressureTimedOut
		case pixelBufferPoolUnavailable
		case pixelBufferLockFailed(CVReturn)
		case pixelBufferCreateFailed(CVReturn)
	}

	static let inputReadinessPollInterval: Duration = .milliseconds(10)
	static let inputReadinessTimeout: Duration = .seconds(2)

	let assetWriter: AVAssetWriter
	let outputURL: URL
	let workingURL: URL
	private var didPublish = false
	private var audioFormat: CMAudioFormatDescription?
	private var audioEndTime: CMTime?
	private var audioTimestampOffset = CMTime.zero
	fileprivate private(set) var bufferedAudio: [CMSampleBuffer] = []
	private static let audioChopWindow = CMTime(value: 1, timescale: 2)
	private static let maximumBufferedAudioPackets = 128
	private var lastVideoSample: CMSampleBuffer?

	var startTime: CMTime

	var name: String

	init(
		startTime: CMTime,
		name: String,
		type: AVFileType,
		recordingDirectory: URL,
		recordingDate: Date? = nil,
	) throws {
		@Dependency(\.date) var date

		self.startTime = startTime
		self.name = name

		let recordingDate = recordingDate ?? date.now
		let startDate = recordingDate.formatted(
			Date.ISO8601FormatStyle(
				dateSeparator: .dash,
				timeZone: .autoupdatingCurrent,
			)
			.year().month().day(),
		)
		let time = recordingDate.formatted(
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
		let url = recordingDirectory
			.appending(component: startDate)
			.appending(component: section)
			.appendingPathExtension(for: UTType(type.rawValue) ?? .quickTimeMovie)

		try FileManager.default.createDirectory(
			at: url.deletingLastPathComponent(),
			withIntermediateDirectories: true,
		)

		outputURL = url
		workingURL = url.appendingPathExtension("partial")
		assetWriter = try AVAssetWriter(url: workingURL, fileType: type)
		assetWriter.shouldOptimizeForNetworkUse = false
		let fragmentInterval = CMTime(seconds: 10, preferredTimescale: 30)
		assetWriter.initialMovieFragmentInterval = fragmentInterval
		assetWriter.movieFragmentInterval = fragmentInterval

		assetWriter.initialSegmentStartTime = startTime
	}

	deinit {
		if !didPublish, assetWriter.status == .unknown {
			try? FileManager.default.removeItem(at: workingURL)
		}
	}

	func finish(at endTime: CMTime) async throws {
		guard !didPublish else { return }
		if assetWriter.status != .completed {
			guard assetWriter.status == .writing else {
				throw assetWriter.error ?? AssetWriterError.invalidWriterStatus(assetWriter.status)
			}

			try await padMedia(through: endTime)
			markInputsAsFinished()
			if endTime.isNumeric, endTime >= startTime {
				assetWriter.endSession(atSourceTime: endTime)
			}

			await withCheckedContinuation { continuation in
				assetWriter.finishWriting {
					continuation.resume()
				}
			}

			guard assetWriter.status == .completed else {
				throw assetWriter.error ?? AssetWriterError.invalidWriterStatus(assetWriter.status)
			}
		}

		try FileManager.default.moveItem(at: workingURL, to: outputURL)
		didPublish = true
	}

	func padMedia(through endTime: CMTime) async throws {}

	func markInputsAsFinished() {}

	func startWriting() throws {
		guard assetWriter.startWriting() else {
			throw assetWriter.error ?? AssetWriterError.notStarted
		}
		assetWriter.startSession(atSourceTime: startTime)
	}

	func isValid(for time: CMTime) -> Bool {
		guard assetWriter.status == .writing else { return false }
		guard time >= startTime else { return false }

		return true
	}

	func appendAudio(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput) async throws {
		// A marker can arrive behind media already in the source queue. Keep a
		// short PCM tail editable, since a WAV writer cannot retract samples.
		try assetWriter.checkWritable()
		bufferedAudio.append(sampleBuffer)
		while let first = bufferedAudio.first,
		      bufferedAudio.count > Self.maximumBufferedAudioPackets || sampleBuffer.presentationTimeStamp - first.presentationTimeStamp >= Self.audioChopWindow
		{
			try await writeAudio(first, to: input)
			bufferedAudio.removeFirst()
		}
	}

	private func writeAudio(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput) async throws {
		guard let format = sampleBuffer.formatDescription,
		      let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)
		else { throw MediaPaddingError.unsupportedAudioFormat }
		audioFormat = format
		let rate = CMTimeScale(description.pointee.mSampleRate)
		if audioEndTime == nil {
			// Snap the command to the source's PCM grid once. Both sides of a
			// half-sample cut must choose the same sample, even when this packet
			// arrives after the cut and its offset to the command is negative.
			let offset = startTime - sampleBuffer.presentationTimeStamp
			let sample = CMTimeConvertScale(offset + CMTime(value: 1, timescale: 2 * rate), timescale: rate, method: .roundTowardNegativeInfinity)
			let firstTime = sampleBuffer.presentationTimeStamp + sample
			audioEndTime = firstTime
			audioTimestampOffset = startTime - firstTime
		}
		try await fillAudio(through: sampleBuffer.presentationTimeStamp, input: input)
		guard let time = audioEndTime, let trimmed = try sampleBuffer.audioSamples(startingAt: time) else { return }
		let aligned = try trimmed.retimed(at: time + audioTimestampOffset, sampleDuration: CMTime(value: 1, timescale: rate))
		try await append(aligned, to: input)
		// Count samples actually written, including silence and excluding overlaps.
		audioEndTime = time + aligned.duration
	}

	func finishAudio(through endTime: CMTime, input: AVAssetWriterInput) async throws {
		for packet in bufferedAudio {
			if let prefix = try packet.audioSamples(endingAt: endTime) {
				try await writeAudio(prefix, to: input)
			}
		}
		bufferedAudio.removeAll()
		try await fillAudio(through: endTime, input: input)
	}

	private func fillAudio(through endTime: CMTime, input: AVAssetWriterInput) async throws {
		guard let audioFormat,
		      let description = CMAudioFormatDescriptionGetStreamBasicDescription(audioFormat)
		else { return }
		let sampleRate = CMTimeScale(description.pointee.mSampleRate)
		var time = audioEndTime ?? startTime
		var remaining = CMTimeConvertScale(endTime - time, timescale: sampleRate, method: .roundHalfAwayFromZero).value
		// Generate bounded PCM buffers even when a source was absent for minutes.
		while remaining > 0 {
			let count = Int(min(remaining, 4096))
			let silence = try CMSampleBuffer.silence(format: audioFormat, sampleCount: count, at: time + audioTimestampOffset)
			try await append(silence, to: input)
			time = time + CMTime(value: Int64(count), timescale: sampleRate)
			remaining -= Int64(count)
			audioEndTime = time
		}
	}

	func appendVideo(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput) async throws {
		if lastVideoSample == nil, sampleBuffer.presentationTimeStamp > startTime {
			let firstFrame = try sampleBuffer.retimed(at: startTime, sampleDuration: sampleBuffer.presentationTimeStamp - startTime)
			try await append(firstFrame, to: input)
		}
		try await append(sampleBuffer, to: input)
		lastVideoSample = sampleBuffer
	}

	func extendVideo(through endTime: CMTime, input: AVAssetWriterInput) async throws {
		guard let sample = lastVideoSample,
		      endTime > sample.presentationTimeStamp + sample.duration
		else { return }
		let duration = sample.duration
		let heldFrame = try sample.retimed(at: endTime - duration, sampleDuration: duration)
		try await append(heldFrame, to: input)
	}

	private func append(_ sampleBuffer: CMSampleBuffer, to input: AVAssetWriterInput) async throws {
		try assetWriter.checkWritable()
		try await waitUntilReady(input)
		if !input.append(sampleBuffer) {
			try assetWriter.checkWritable()
			throw AssetWriterError.appendFailed
		}
	}

	func waitUntilReady(_ input: AVAssetWriterInput) async throws {
		let clock = ContinuousClock()
		let start = clock.now
		do {
			try await Self.waitUntilReady(
				isReady: { input.isReadyForMoreMediaData },
				checkWritable: { try self.assetWriter.checkWritable() },
				elapsed: { start.duration(to: clock.now) },
				sleep: { try await clock.sleep(for: $0) },
			)
		} catch Error.inputBackpressureTimedOut {
			log.warning("Asset writer \(input.mediaType.rawValue) input remained backpressured for \(Self.inputReadinessTimeout); restarting the writer")
			throw Error.inputBackpressureTimedOut
		}
	}

	static func waitUntilReady(
		isReady: () -> Bool,
		checkWritable: () throws -> Void,
		elapsed: () -> Duration,
		sleep: (Duration) async throws -> Void,
	) async throws {
		let deadline = elapsed() + inputReadinessTimeout

		while true {
			try Task.checkCancellation()
			try checkWritable()
			guard !isReady() else { return }

			let currentTime = elapsed()
			guard currentTime < deadline else {
				throw Error.inputBackpressureTimedOut
			}

			let interval = min(inputReadinessPollInterval, deadline - currentTime)
			try await sleep(interval)
		}
	}
}

final class AudioWriterSession: WriterSession, AudioWriting {
	let audioInput: AVAssetWriterInput

	let sampleRate: Int
	let numberOfChannels: Int

	init(
		startTime: CMTime,
		name: String,
		sampleRate: Int,
		numberOfChannels: Int,
		encodingConfig: AudioEncodingConfig,
		recordingDirectory: URL,
		recordingDate: Date? = nil,
	) throws {
		self.sampleRate = sampleRate
		self.numberOfChannels = numberOfChannels

		audioInput = AVAssetWriterInput(
			mediaType: .audio,
			outputSettings: audioOutputSettings(
				sampleRate: sampleRate,
				numberOfChannels: numberOfChannels,
				encodingConfig: encodingConfig,
			),
		)

		let fileType: AVFileType
		switch encodingConfig.format {
		case .aac:
			fileType = .m4a
		case .pcm:
			fileType = .wav
		}

		try super.init(startTime: startTime, name: name, type: fileType, recordingDirectory: recordingDirectory, recordingDate: recordingDate)

		audioInput.expectsMediaDataInRealTime = true
		guard assetWriter.canAdd(audioInput) else {
			throw AssetWriterError.cannotAddInput(.audio)
		}
		assetWriter.add(audioInput)

		try startWriting()
	}

	func appendAudio(_ sampleBuffer: CMSampleBuffer) async throws {
		try await appendAudio(sampleBuffer, to: audioInput)
	}

	override func padMedia(through endTime: CMTime) async throws {
		try await finishAudio(through: endTime, input: audioInput)
	}

	override func markInputsAsFinished() {
		audioInput.markAsFinished()
	}
}

private func audioOutputSettings(
	sampleRate: Int,
	numberOfChannels: Int,
	encodingConfig: AudioEncodingConfig,
) -> [String: Any] {
	var outputSettings: [String: Any] = [:]

	let outputNumberOfChannels: Int
	let outputSampleRate: Double

	switch encodingConfig.format {
	case let .aac(bitrate: bitrate):
		outputSettings[AVFormatIDKey] = kAudioFormatMPEG4AAC
		outputSettings[AVEncoderBitRateKey] = bitrate
		outputSampleRate = closestAACEncodeSampleRate(to: Double(sampleRate))

		// if this is greater than 2 we must add AVChannelLayoutKey
		outputNumberOfChannels = min(numberOfChannels, 2) // limit to stereo
	case .pcm:
		outputSettings[AVFormatIDKey] = kAudioFormatLinearPCM
		outputSettings[AVLinearPCMBitDepthKey] = 24
		outputSettings[AVLinearPCMIsBigEndianKey] = false
		outputSettings[AVLinearPCMIsFloatKey] = false
		outputSettings[AVLinearPCMIsNonInterleaved] = false
		outputSampleRate = Double(sampleRate)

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

	outputSettings[AVSampleRateKey] = outputSampleRate
	outputSettings[AVNumberOfChannelsKey] = outputNumberOfChannels

	return outputSettings
}

private func closestAACEncodeSampleRate(to sampleRate: Double) -> Double {
	guard sampleRate > 0 else { return 48000 }

	let supportedRanges = aacEncodeSampleRateRanges
	guard !supportedRanges.isEmpty else {
		return min(sampleRate, 48000)
	}

	return supportedRanges
		.map { range in
			min(max(sampleRate, range.mMinimum), range.mMaximum)
		}
		.min { lhs, rhs in
			let lhsDistance = abs(lhs - sampleRate)
			let rhsDistance = abs(rhs - sampleRate)
			if lhsDistance != rhsDistance {
				return lhsDistance < rhsDistance
			}
			return lhs < rhs
		} ?? min(sampleRate, 48000)
}

private let aacEncodeSampleRateRanges: [AudioValueRange] = {
	var formatID = kAudioFormatMPEG4AAC
	var propertySize: UInt32 = 0
	guard AudioFormatGetPropertyInfo(
		kAudioFormatProperty_AvailableEncodeSampleRates,
		UInt32(MemoryLayout.size(ofValue: formatID)),
		&formatID,
		&propertySize,
	) == noErr else {
		return []
	}

	var ranges = [AudioValueRange](
		repeating: .init(),
		count: Int(propertySize) / MemoryLayout<AudioValueRange>.size,
	)
	guard
		!ranges.isEmpty,
		AudioFormatGetProperty(
			kAudioFormatProperty_AvailableEncodeSampleRates,
			UInt32(MemoryLayout.size(ofValue: formatID)),
			&formatID,
			&propertySize,
			&ranges,
		) == noErr
	else {
		return []
	}

	return ranges
}()

private func defaultBitrate(for size: CGSize) -> Int {
	if size.width * size.height > 1920 * 1080 {
		return 30 * 1000 * 1000
	} else {
		return 15 * 1000 * 1000
	}
}

func videoOutputSettings(
	size: CGSize,
	expectedFrameRate: Double?,
	encodingConfig: VideoEncodingConfig,
) -> [String: Any] {
	let codec = encodingConfig.codec

	var videoCompressionProperties: [CFString: Any] = [
		kVTCompressionPropertyKey_RealTime: true,
	]
	if let expectedFrameRate {
		videoCompressionProperties[kVTCompressionPropertyKey_ExpectedFrameRate] = expectedFrameRate
	}

	if !codec.isProRes {
		videoCompressionProperties[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality] = false
		videoCompressionProperties[kVTCompressionPropertyKey_AllowFrameReordering] = true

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

	return [
		AVVideoCodecKey: codec.avCodecType,
		AVVideoCompressionPropertiesKey: videoCompressionProperties,
		AVVideoWidthKey: size.width,
		AVVideoHeightKey: size.height,
	]
}

final class VideoWriterSession: WriterSession {
	let videoInput: AVAssetWriterInput

	let size: CGSize

	init(
		startTime: CMTime,
		name: String,
		size: CGSize,
		expectedFrameRate: Double?,
		encodingConfig: VideoEncodingConfig,
		recordingDirectory: URL,
		recordingDate: Date? = nil,
	) throws {
		self.size = size

		videoInput = AVAssetWriterInput(
			mediaType: .video,
			outputSettings: videoOutputSettings(
				size: size,
				expectedFrameRate: expectedFrameRate,
				encodingConfig: encodingConfig,
			),
		)

		try super.init(startTime: startTime, name: name, type: .mov, recordingDirectory: recordingDirectory, recordingDate: recordingDate)

		videoInput.expectsMediaDataInRealTime = true
		guard assetWriter.canAdd(videoInput) else {
			throw AssetWriterError.cannotAddInput(.video)
		}
		assetWriter.add(videoInput)

		try startWriting()
	}

	func appendVideo(_ sampleBuffer: CMSampleBuffer) async throws {
		try await appendVideo(sampleBuffer, to: videoInput)
	}

	override func padMedia(through endTime: CMTime) async throws {
		try await extendVideo(through: endTime, input: videoInput)
	}

	override func markInputsAsFinished() {
		videoInput.markAsFinished()
	}
}

final class CombinedWriterSession: WriterSession, AudioWriting {
	let audioInput: AVAssetWriterInput
	let videoInput: AVAssetWriterInput

	let sampleRate: Int
	let numberOfChannels: Int
	let size: CGSize

	init(
		startTime: CMTime,
		name: String,
		size: CGSize,
		expectedFrameRate: Double?,
		videoEncodingConfig: VideoEncodingConfig,
		sampleRate: Int,
		numberOfChannels: Int,
		audioEncodingConfig: AudioEncodingConfig,
		recordingDirectory: URL,
		recordingDate: Date? = nil,
	) throws {
		self.sampleRate = sampleRate
		self.numberOfChannels = numberOfChannels
		self.size = size

		audioInput = AVAssetWriterInput(
			mediaType: .audio,
			outputSettings: audioOutputSettings(
				sampleRate: sampleRate,
				numberOfChannels: numberOfChannels,
				encodingConfig: audioEncodingConfig,
			),
		)
		videoInput = AVAssetWriterInput(
			mediaType: .video,
			outputSettings: videoOutputSettings(
				size: size,
				expectedFrameRate: expectedFrameRate,
				encodingConfig: videoEncodingConfig,
			),
		)

		try super.init(startTime: startTime, name: name, type: .mov, recordingDirectory: recordingDirectory, recordingDate: recordingDate)

		audioInput.expectsMediaDataInRealTime = true
		videoInput.expectsMediaDataInRealTime = true
		guard assetWriter.canAdd(audioInput) else {
			throw AssetWriterError.cannotAddInput(.audio)
		}
		guard assetWriter.canAdd(videoInput) else {
			throw AssetWriterError.cannotAddInput(.video)
		}
		assetWriter.add(audioInput)
		assetWriter.add(videoInput)

		try startWriting()
	}

	func canAppendAudio(sampleRate: Int, numberOfChannels: Int) -> Bool {
		self.sampleRate == sampleRate && self.numberOfChannels == numberOfChannels
	}

	func appendAudio(_ sampleBuffer: CMSampleBuffer) async throws {
		try await appendAudio(sampleBuffer, to: audioInput)
	}

	func appendVideo(_ sampleBuffer: CMSampleBuffer) async throws {
		try await appendVideo(sampleBuffer, to: videoInput)
	}

	override func padMedia(through endTime: CMTime) async throws {
		try await finishAudio(through: endTime, input: audioInput)
		try await extendVideo(through: endTime, input: videoInput)
	}

	override func markInputsAsFinished() {
		audioInput.markAsFinished()
		videoInput.markAsFinished()
	}
}

struct CVError: Error {
	var status: CVReturn
}
