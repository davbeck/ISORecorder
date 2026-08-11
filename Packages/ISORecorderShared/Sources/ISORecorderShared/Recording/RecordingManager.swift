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

	var isActive: Bool { get nonmutating set }

	var currentItemName: String { get nonmutating set }

	var recordingDirectory: URL { get }

	var isUsingFallbackRecordingDirectory: Bool { get }

	var sources: [SourceManager] { get }

	@discardableResult
	func update(source: Source) -> Task<Void, Never>?

	func chop()
}

extension RecordingManagerProtocol {
	func setActive(_ active: Bool) {
		self.isActive = active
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
	@Dependency(\.recordingDestinationAvailability) private var recordingDestinationAvailability

	private var isProPresenterActive: Bool? {
		didSet {
			guard isProPresenterActive != oldValue else { return }
			if !isStopping, let isProPresenterActive {
				self.isActive = isProPresenterActive
			}
		}
	}

	var isActive = false
	private var isStopping = false

	private(set) var recordingDirectory = Configuration.defaultRecordingDirectoryURL

	private(set) var isUsingFallbackRecordingDirectory = false

	var proPresenterClient: ProPresenterClient? {
		proPresenter.client
	}

	nonisolated init() {}

	func start() async {
		self.trackRecordingDirectory()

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
	private var unavailableSourcesTask: Task<Void, Never>?
	@ObservationIgnored
	private var recorderStopTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

	static let recordingDirectoryRefreshInterval: Duration = .seconds(5)
	static let unavailableSourceRefreshInterval: Duration = .seconds(2)

	deinit {
		recordingDirectoryTask?.cancel()
		unavailableSourcesTask?.cancel()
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
		let preferredDirectory = configuration.recordingDirectory
		let shouldUseFallback = preferredDirectory != Configuration.defaultRecordingDirectoryURL
			&& !recordingDestinationAvailability.ensureAvailable(preferredDirectory)
		let newRecordingDirectory = shouldUseFallback
			? Configuration.defaultRecordingDirectoryURL
			: preferredDirectory

		guard newRecordingDirectory != recordingDirectory
			|| shouldUseFallback != isUsingFallbackRecordingDirectory
		else { return }

		recordingDirectory = newRecordingDirectory
		isUsingFallbackRecordingDirectory = shouldUseFallback
	}

	func authorize(_ type: AVMediaType) async {
		let status = AVCaptureDevice.authorizationStatus(for: type)

		if status == .notDetermined {
			await AVCaptureDevice.requestAccess(for: type)
		}
	}

	func stop() async {
		guard !isStopping else {
			await waitForRecorderStops()
			return
		}

		isStopping = true
		isActive = false
		recordingDirectoryTask?.cancel()
		recordingDirectoryTask = nil
		unavailableSourcesTask?.cancel()
		unavailableSourcesTask = nil

		let recorders = Array(recorders.values)
		self.recorders.removeAll()
		for recorder in recorders {
			beginStopping(recorder)
		}

		await waitForRecorderStops()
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
		withObservationTracking {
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

	private func reconcileCapture() {
		guard !isStopping else { return }

		if isActive {
			let sources = sources
			let recordingDirectory = recordingDirectory

			// stop and remove recorders no longer being tracked
			for (sourceID, recorder) in recorders {
				if !sources.contains(where: {
					$0.id == sourceID
						&& $0.connectionType == recorder.connectionID
						&& $0.frameSource != nil
				}) {
					recorders.removeValue(forKey: sourceID)
					beginStopping(recorder)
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
					Task {
						await recorder.update(
							activeItem: activeItem,
							videoEncodingConfig: source.videoEncodingConfig,
							audioEncodingConfig: source.audioEncodingConfig,
							recordingOutputMode: source.recordingOutputMode,
							recordingDirectory: recordingDirectory,
							activeItemID: choppingItemID,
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
						activeItemID: choppingItemID,
					)
					recorders[source.id] = recorder

					Task {
						await recorder.start()
					}
				}
			}
		} else {
			// stop all recorders
			for (_, recorder) in recorders {
				beginStopping(recorder)
			}
			recorders.removeAll()
		}
	}

	private func beginStopping(_ recorder: StreamSession) {
		let id = ObjectIdentifier(recorder)
		guard recorderStopTasks[id] == nil else { return }

		recorderStopTasks[id] = Task {
			await recorder.stop()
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
		for (_, recorder) in recorders {
			Task {
				await recorder.chop()
			}
		}
	}
}

@MainActor
@Observable
final class RecordingManagerMock: RecordingManagerProtocol {
	func start() async {}
	func stop() async {
		isActive = false
	}

	func update(source: Source) -> Task<Void, Never>? { nil }

	var isActive: Bool = false

	var currentItemName: String = ""

	var recordingDirectory = Configuration.defaultRecordingDirectoryURL

	var isUsingFallbackRecordingDirectory = false

	private(set) var recorders: [Source.ID: StreamSession] = [:]

	let sources: [SourceManager]

	nonisolated init(sources: [SourceManager] = []) {
		self.sources = sources
	}

	func chop() {}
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
