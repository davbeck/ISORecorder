import AVFoundation
import Cocoa
import Dependencies
import IssueReporting
import NDI
import OSLog
import ProPresenter
import Sharing
internal import Combine

@MainActor
public protocol RecordingManagerProtocol: Sendable {
	func start() async
	func stop() async
	func setActive(_ active: Bool) async

	var isActive: Bool { get }
	var isStartingRecording: Bool { get }
	var isStoppingRecording: Bool { get }

	var currentItemName: String { get nonmutating set }

	var recordingDirectory: URL { get }

	var isUsingFallbackRecordingDirectory: Bool { get }
	var shouldShowFallbackRecordingDirectoryWarning: Bool { get }

	var sources: [SourceManager] { get }

	@discardableResult
	func update(source: Source) -> Task<Void, Never>?

	func chop()
}

@MainActor
final class RecorderCommandQueue<Recorder: AnyObject & Sendable> {
	private struct Entry {
		var tail: Task<Void, Never>
		var isFinishing: Bool
	}

	private var entries: [ObjectIdentifier: Entry] = [:]

	nonisolated init() {}

	@discardableResult
	func enqueue(
		for recorder: Recorder,
		operation: @escaping @Sendable (Recorder) async -> Void,
	) -> Task<Void, Never>? {
		let id = ObjectIdentifier(recorder)
		guard entries[id]?.isFinishing != true else { return nil }

		return append(
			to: recorder,
			id: id,
			isFinishing: false,
			operation: operation,
		)
	}

	@discardableResult
	func finish(
		_ recorder: Recorder,
		operation: @escaping @Sendable (Recorder) async -> Void,
	) -> Task<Void, Never> {
		let id = ObjectIdentifier(recorder)
		if let entry = entries[id], entry.isFinishing {
			return entry.tail
		}

		return append(
			to: recorder,
			id: id,
			isFinishing: true,
			operation: operation,
		)
	}

	func remove(_ recorder: Recorder) {
		let id = ObjectIdentifier(recorder)
		guard entries[id]?.isFinishing == true else { return }
		entries[id] = nil
	}

	private func append(
		to recorder: Recorder,
		id: ObjectIdentifier,
		isFinishing: Bool,
		operation: @escaping @Sendable (Recorder) async -> Void,
	) -> Task<Void, Never> {
		let previousTask = entries[id]?.tail
		let task = Task {
			await previousTask?.value
			await operation(recorder)
		}
		entries[id] = Entry(tail: task, isFinishing: isFinishing)
		return task
	}
}

@MainActor
@Observable
final class RecordingManager: RecordingManagerProtocol {
	@ObservationIgnored
	@Shared(.configuration) private var configuration

	@ObservationIgnored
	@Dependency(\.proPresenter) private var proPresenter

	@ObservationIgnored
	@Dependency(\.frameSource) private var frameSource

	@ObservationIgnored
	@Dependency(\.continuousClock) private var clock

	@ObservationIgnored
	@Dependency(\.date) private var date

	@ObservationIgnored
	@Dependency(\.calendar) private var calendar

	@ObservationIgnored
	@Dependency(\.recordingDestinationAvailability) private var recordingDestinationAvailability

	@ObservationIgnored
	@Dependency(\.recordingVolumeController) private var recordingVolumeController

	@ObservationIgnored
	@Dependency(\.recordingRetention) private var recordingRetention

	private var isProPresenterActive: Bool? {
		didSet {
			guard isProPresenterActive != oldValue else { return }
			if !isShuttingDown, let isProPresenterActive {
				proPresenterRecordingTransitionTask = Task { [weak self] in
					await self?.setActive(isProPresenterActive)
				}
			}
		}
	}

	var isActive = false {
		didSet {
			guard isActive != oldValue else { return }
			if isActive {
				startRecordingRetentionChecks()
			} else {
				stopRecordingRetentionChecks()
			}
		}
	}

	private(set) var isStartingRecording = false
	private(set) var isStoppingRecording = false
	private var desiredIsActive = false
	private var isShuttingDown = false
	@ObservationIgnored
	private var recordingTransitionTask: Task<Void, Never>?
	@ObservationIgnored
	private(set) var proPresenterRecordingTransitionTask: Task<Void, Never>?
	private var resolvedRecordingDirectory: (configured: URL, resolved: URL)?
	private var activeRecordingVolumeURL: URL?

	private(set) var recordingDirectory = Configuration.defaultRecordingDirectoryURL

	private(set) var isUsingFallbackRecordingDirectory = false
	var shouldShowFallbackRecordingDirectoryWarning: Bool {
		isUsingFallbackRecordingDirectory
			&& (isActive
				|| !configuration.automaticallyMountRecordingVolume
				|| configuration.recordingVolumeIdentity == nil)
	}

	var proPresenterClient: ProPresenterClient? {
		proPresenter.client
	}

	nonisolated init() {}

	func start() async {
		self.trackRecordingDirectory()
		log.info("App recording services starting (recording directory: \(recordingDirectory.path(percentEncoded: false)), sources: \(configuration.sources.count))")

		await authorize(.audio)
		await authorize(.video)

		self.trackIsActive()
		self.trackProPresenterItem()
		self.trackCapture()
		self.trackUnavailableSources()
	}

	@ObservationIgnored
	private var recordingDirectoryTask: Task<Void, Never>?
	@ObservationIgnored
	private var recordingRetentionTask: Task<Void, Never>?
	@ObservationIgnored
	private var unavailableSourcesTask: Task<Void, Never>?
	@ObservationIgnored
	private var recorderStopTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
	@ObservationIgnored
	private let recorderCommands = RecorderCommandQueue<StreamSession>()

	static let recordingDirectoryRefreshInterval: Duration = .seconds(5)
	static let recordingRetentionInterval: Duration = .seconds(5 * 60)
	static let unavailableSourceRefreshInterval: Duration = .seconds(2)

	deinit {
		recordingDirectoryTask?.cancel()
		recordingRetentionTask?.cancel()
		unavailableSourcesTask?.cancel()
		recordingTransitionTask?.cancel()
		proPresenterRecordingTransitionTask?.cancel()
	}

	func trackRecordingDirectory() {
		guard recordingDirectoryTask == nil else { return }

		observePreferredRecordingDirectory()

		let timer = clock.timer(interval: Self.recordingDirectoryRefreshInterval)
		recordingDirectoryTask = Task { [weak self] in
			for await _ in timer {
				guard let self else { return }
				self.updateRecordingDirectory()
			}
		}
	}

	private func observePreferredRecordingDirectory() {
		withObservationTracking {
			self.updateRecordingDirectory()
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.observePreferredRecordingDirectory()
				}
			}
		}
	}

	func updateRecordingDirectory() {
		let previousRecordingDirectory = recordingDirectory
		let wasUsingFallbackRecordingDirectory = isUsingFallbackRecordingDirectory
		let preferredDirectory = configuration.recordingDirectory
		let resolvedDirectory: URL
		if
			let resolvedRecordingDirectory,
			resolvedRecordingDirectory.configured == preferredDirectory,
			recordingDestinationAvailability.ensureAvailable(resolvedRecordingDirectory.resolved)
		{
			resolvedDirectory = resolvedRecordingDirectory.resolved
		} else {
			resolvedRecordingDirectory = nil
			resolvedDirectory = preferredDirectory
		}
		let shouldUseFallback = preferredDirectory != Configuration.defaultRecordingDirectoryURL
			&& !recordingDestinationAvailability.ensureAvailable(resolvedDirectory)
		let newRecordingDirectory = shouldUseFallback
			? Configuration.defaultRecordingDirectoryURL
			: resolvedDirectory
		if !shouldUseFallback {
			updateRecordingVolumeInformation(from: resolvedDirectory)
		}

		recordingDirectory = newRecordingDirectory
		isUsingFallbackRecordingDirectory = shouldUseFallback
		log.setRecordingDirectory(newRecordingDirectory)

		guard newRecordingDirectory != previousRecordingDirectory
			|| shouldUseFallback != wasUsingFallbackRecordingDirectory
		else { return }

		let path = newRecordingDirectory.path(percentEncoded: false)
		if shouldUseFallback {
			log.warning("Recording destination unavailable; using fallback directory: \(path)")
		} else {
			log.info("Recording directory changed to: \(path)")
		}
	}

	private func updateRecordingVolumeInformation(from directory: URL) {
		guard
			let information = recordingVolumeController.information(directory),
			information.isExternal,
			configuration.recordingVolumeRelativePath != information.identity.relativePath
			|| configuration.recordingVolumeName != information.identity.name
			|| configuration.recordingVolumeUUID != information.identity.uuid
		else { return }

		$configuration.withLock {
			$0.recordingVolumeRelativePath = information.identity.relativePath
			$0.recordingVolumeName = information.identity.name
			$0.recordingVolumeUUID = information.identity.uuid
		}
	}

	private func startRecordingRetentionChecks() {
		guard recordingRetentionTask == nil else { return }

		let timer = clock.timer(interval: Self.recordingRetentionInterval)
		recordingRetentionTask = Task(priority: .utility) { [weak self] in
			await self?.deleteOldRecordingsIfNeeded()

			for await _ in timer {
				guard let self, self.isActive else { return }
				await self.deleteOldRecordingsIfNeeded()
			}
		}
	}

	private func stopRecordingRetentionChecks() {
		recordingRetentionTask?.cancel()
		recordingRetentionTask = nil
	}

	func deleteOldRecordingsIfNeeded() async {
		guard configuration.automaticallyDeleteOldRecordings else { return }

		do {
			let deletedDirectories = try await recordingRetention.deleteOldRecordingsIfNeeded(
				recordingDirectory,
				date.now,
				calendar,
			)
			guard !deletedDirectories.isEmpty else { return }
			log.warning("Deleted \(deletedDirectories.count) old recording day folders to free storage")
		} catch {
			log.error("Failed to delete old recordings while storage was low", error)
		}
	}

	func authorize(_ type: AVMediaType) async {
		let status = AVCaptureDevice.authorizationStatus(for: type)

		if status == .notDetermined {
			let granted = await AVCaptureDevice.requestAccess(for: type)
			log.info("Requested \(type.rawValue) capture permission (granted: \(granted))")
		} else if status == .denied || status == .restricted {
			log.warning("\(type.rawValue) capture permission unavailable (status: \(status.rawValue))")
		} else {
			log.info("\(type.rawValue) capture permission ready")
		}
	}

	func setActive(_ active: Bool) async {
		guard !isShuttingDown || !active else { return }

		if desiredIsActive != active {
			log.info("Recording \(active ? "start" : "stop") requested")
		}
		desiredIsActive = active
		if recordingTransitionTask == nil {
			recordingTransitionTask = Task { [weak self] in
				await self?.runRecordingTransitions()
			}
		}
		await recordingTransitionTask?.value
	}

	private func runRecordingTransitions() async {
		while desiredIsActive != isActive {
			if desiredIsActive {
				await startRecording()
			} else {
				await stopRecording()
			}
		}
		recordingTransitionTask = nil
	}

	private func startRecording() async {
		isStartingRecording = true
		activeRecordingVolumeURL = nil
		await prepareRecordingDirectory()

		guard desiredIsActive, !isShuttingDown else {
			await unmountActiveRecordingVolumeIfNeeded()
			isStartingRecording = false
			return
		}

		if let information = recordingVolumeController.information(recordingDirectory), information.isExternal {
			activeRecordingVolumeURL = information.mountedVolumeURL
		}
		log.info("Starting recording (directory: \(recordingDirectory.path(percentEncoded: false)), sources: \(sources.count))")
		isActive = true
		let recorderStartTasks = reconcileCapture()
		for task in recorderStartTasks {
			await task.value
		}
		isStartingRecording = false
		log.info("Recording started (recorders: \(recorders.count))")
	}

	private func prepareRecordingDirectory() async {
		updateRecordingDirectory()
		guard
			isUsingFallbackRecordingDirectory,
			configuration.automaticallyMountRecordingVolume,
			let identity = configuration.recordingVolumeIdentity
		else { return }

		do {
			log.info("Attempting to mount recording volume: \(identity.name)")
			guard let volumeURL = try await recordingVolumeController.mount(identity) else {
				log.warning("Recording volume was not found: \(identity.name)")
				return
			}
			activeRecordingVolumeURL = volumeURL
			let mountedDirectory = identity.destinationURL(mountedAt: volumeURL)
			guard recordingDestinationAvailability.ensureAvailable(mountedDirectory) else {
				log.warning("Mounted recording directory is unavailable: \(mountedDirectory.path(percentEncoded: false))")
				return
			}

			resolvedRecordingDirectory = (
				configured: configuration.recordingDirectory,
				resolved: mountedDirectory,
			)
			updateRecordingDirectory()
			log.info("Mounted recording volume at: \(volumeURL.path(percentEncoded: false))")
		} catch {
			log.error("Failed to mount the recording volume", error)
		}
	}

	private func stopRecording() async {
		isStoppingRecording = true
		log.info("Stopping recording (recorders: \(recorders.count))")
		isActive = false
		reconcileCapture()
		await waitForRecorderStops()
		await unmountActiveRecordingVolumeIfNeeded()
		isStoppingRecording = false
		log.info("Recording stopped")
	}

	private func unmountActiveRecordingVolumeIfNeeded() async {
		defer { activeRecordingVolumeURL = nil }
		if
			configuration.automaticallyMountRecordingVolume,
			configuration.automaticallyUnmountRecordingVolume,
			let activeRecordingVolumeURL
		{
			do {
				log.info("Unmounting recording volume: \(activeRecordingVolumeURL.path(percentEncoded: false))")
				try await recordingVolumeController.unmount(activeRecordingVolumeURL)
				resolvedRecordingDirectory = nil
				updateRecordingDirectory()
				log.info("Recording volume unmounted")
			} catch {
				log.error("Failed to unmount the recording volume", error)
			}
		}
	}

	func stop() async {
		guard !isShuttingDown else {
			await recordingTransitionTask?.value
			await waitForRecorderStops()
			return
		}

		isShuttingDown = true
		log.info("App recording services stopping")
		await setActive(false)
		recordingDirectoryTask?.cancel()
		recordingDirectoryTask = nil
		unavailableSourcesTask?.cancel()
		unavailableSourcesTask = nil

		await waitForRecorderStops()
		log.info("App recording services stopped")
	}

	func trackIsActive() {
		self.isProPresenterActive = withObservationTracking {
			if self.configuration.proPresenter.startAndStopOnCapture, let status = proPresenterClient?.captureStatus?.status {
				// unless status is loaded, don't change anything
				status != .inactive
			} else {
				nil
			}
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.trackIsActive()
				}
			}
		}
	}

	var currentItemName: String = ""
	private(set) var currentItemID: UUID?

	var choppingItemID: UUID? {
		configuration.proPresenter.chopOnItem ? currentItemID : nil
	}

	private var recorders: [Source.ID: StreamSession] = [:]
	@ObservationIgnored
	private var connections: [ConnectionID: any FrameSource] = [:]
	@ObservationIgnored
	private var connectionFormatConfigs: [ConnectionID: AVDeviceFormatConfig] = [:]
	var sources: [SourceManager] {
		let configSources = configuration.sources
		let configSourceIDs = configSources.map(\.connectionType)

		connections = connections.filter { configSourceIDs.contains($0.key) }
		connectionFormatConfigs = connectionFormatConfigs.filter { configSourceIDs.contains($0.key) }

		let sources = configSources.map { source -> SourceManager in
			let recorder = self.recorders[source.id]

			if let frameSource = connections[source.connectionType] {
				updateFormatIfNeeded(for: source, frameSource: frameSource)
				return SourceManager(config: source, frameSource: frameSource, recorder: recorder)
			} else {
				guard let frameSource = self.frameSource.create(for: source) else {
					return SourceManager(config: source, frameSource: nil, recorder: recorder)
				}
				connections[source.connectionType] = frameSource
				if case .videoDevice = source.connectionType {
					connectionFormatConfigs[source.connectionType] = source.avDeviceFormatConfig
				}

				return SourceManager(config: source, frameSource: frameSource, recorder: recorder)
			}
		}

		return sources
	}

	@discardableResult
	func update(source: Source) -> Task<Void, Never>? {
		guard let frameSource = connections[source.connectionType] else { return nil }
		return updateFormatIfNeeded(for: source, frameSource: frameSource)
	}

	@discardableResult
	private func updateFormatIfNeeded(for source: Source, frameSource: any FrameSource) -> Task<Void, Never>? {
		guard
			case .videoDevice = source.connectionType,
			connectionFormatConfigs[source.connectionType] != source.avDeviceFormatConfig
		else { return nil }

		connectionFormatConfigs[source.connectionType] = source.avDeviceFormatConfig
		return Task {
			await frameSource.update(formatConfig: source.avDeviceFormatConfig)
		}
	}

	func trackCapture() {
		_ = withObservationTracking {
			self.reconcileCapture()
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.trackCapture()
				}
			}
		}
	}

	@discardableResult
	private func reconcileCapture() -> [Task<Void, Never>] {
		guard !isShuttingDown || !isActive else { return [] }
		var recorderStartTasks: [Task<Void, Never>] = []
		let instant = isActive || !recorders.isEmpty ? RecordingInstant.now(date: date.now) : nil

		if isActive {
			let sources = sources
			let recordingDirectory = recordingDirectory
			let activeItemID = choppingItemID

			// stop and remove recorders no longer being tracked
			for (sourceID, recorder) in recorders {
				if !sources.contains(where: {
					$0.id == sourceID
						&& $0.connectionType == recorder.connectionID
						&& $0.frameSource != nil
				}) {
					recorders.removeValue(forKey: sourceID)
					beginStopping(recorder, at: instant)
				}
			}

			for source in sources {
				guard let frameSource = source.frameSource else { continue }

				let activeItem: String = [
					currentItemName,
					source.name,
				]
				.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
				.joined(separator: " ")

				if let recorder = recorders[source.id] {
					recorderCommands.enqueue(for: recorder) { recorder in
						await recorder.update(
							activeItem: activeItem,
							videoEncodingConfig: source.videoEncodingConfig,
							audioEncodingConfig: source.audioEncodingConfig,
							recordingOutputMode: source.recordingOutputMode,
							recordingDirectory: recordingDirectory,
							activeItemID: activeItemID,
							at: instant,
						)
					}
				} else {
					let recorder = StreamSession(
						connectionID: source.connectionType,
						frameSource: frameSource,
						activeItem: activeItem,
						videoEncodingConfig: source.videoEncodingConfig,
						audioEncodingConfig: source.audioEncodingConfig,
						recordingOutputMode: source.recordingOutputMode,
						recordingDirectory: recordingDirectory,
						activeItemID: activeItemID,
					)
					recorders[source.id] = recorder

					if let task = recorderCommands.enqueue(
						for: recorder,
						operation: { recorder in await recorder.start(at: instant) },
					) {
						recorderStartTasks.append(task)
					}
				}
			}
		} else {
			// stop all recorders
			for (_, recorder) in recorders {
				beginStopping(recorder, at: instant)
			}
			recorders.removeAll()
		}

		return recorderStartTasks
	}

	private func beginStopping(_ recorder: StreamSession, at instant: RecordingInstant?) {
		let id = ObjectIdentifier(recorder)
		guard recorderStopTasks[id] == nil else { return }

		let stopTask = recorderCommands.finish(recorder) { recorder in
			await recorder.stop(at: instant)
		}
		recorderStopTasks[id] = Task {
			await stopTask.value
			recorderCommands.remove(recorder)
			self.recorderDidStop(id: id)
		}
	}

	private func recorderDidStop(id: ObjectIdentifier) {
		recorderStopTasks[id] = nil
	}

	private func waitForRecorderStops() async {
		while let task = recorderStopTasks.values.first {
			await task.value
		}
	}

	func trackUnavailableSources() {
		guard unavailableSourcesTask == nil else { return }

		let timer = clock.timer(interval: Self.unavailableSourceRefreshInterval)
		unavailableSourcesTask = Task { [weak self] in
			for await _ in timer {
				guard let self else { return }
				let needsRecorder = self.configuration.sources.contains { source in
					self.connections[source.connectionType] == nil || self.recorders[source.id] == nil
				}
				guard self.isActive, needsRecorder else { continue }

				self.reconcileCapture()
			}
		}
	}

	func trackProPresenterItem() {
		let activeItem = withObservationTracking {
			proPresenterClient?.currentItem
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.trackProPresenterItem()
				}
			}
		}

		self.currentItemName = activeItem?.name ?? ""
		self.currentItemID = activeItem?.id
	}

	func chop() {
		let instant = RecordingInstant.now(date: date.now)
		for (_, recorder) in recorders {
			recorderCommands.enqueue(for: recorder) { recorder in
				await recorder.chop(at: instant)
			}
		}
	}
}

@MainActor
@Observable
final class RecordingManagerMock: RecordingManagerProtocol {
	func start() async {}
	func stop() async {
		await setActive(false)
	}

	func setActive(_ active: Bool) async {
		if active {
			isStartingRecording = true
			isActive = true
			isStartingRecording = false
		} else {
			isStoppingRecording = true
			isActive = false
			isStoppingRecording = false
		}
	}

	func update(source: Source) -> Task<Void, Never>? { nil }

	var isActive: Bool = false
	var isStartingRecording = false
	var isStoppingRecording = false

	var currentItemName: String = ""

	var recordingDirectory = Configuration.defaultRecordingDirectoryURL

	var isUsingFallbackRecordingDirectory = false
	var shouldShowFallbackRecordingDirectoryWarning: Bool {
		isUsingFallbackRecordingDirectory
	}

	private(set) var recorders: [Source.ID: StreamSession] = [:]

	let sources: [SourceManager]

	nonisolated init(sources: [SourceManager] = []) {
		self.sources = sources
	}

	private(set) var chopCount = 0
	func chop() { chopCount += 1 }
}

enum RecordingManagerDependencyKey: DependencyKey {
	static var liveValue: RecordingManagerProtocol {
		RecordingManager()
	}

	static var previewValue: any RecordingManagerProtocol {
		RecordingManagerMock(sources: [
			//			PreviewFrameSource(name: "NDI Camera"),
//			PreviewFrameSource(name: "Webcam", hasAudio: false),
//			PreviewFrameSource(name: "Mic", hasVideo: false),
		])
	}

	static var testValue: any RecordingManagerProtocol {
		RecordingManagerMock()
	}
}

public extension DependencyValues {
	var recordingManager: RecordingManagerProtocol {
		get {
			self[RecordingManagerDependencyKey.self]
		}
		set {
			self[RecordingManagerDependencyKey.self] = newValue
		}
	}
}
