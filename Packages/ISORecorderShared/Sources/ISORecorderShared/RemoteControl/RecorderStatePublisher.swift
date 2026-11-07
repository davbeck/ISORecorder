internal import Combine
import Dependencies
import Foundation
import ISORecorderProtocol
import ProPresenter
import Sharing

@MainActor
final class RecorderStatePublisher {
	@Dependency(\.recordingManager) private var manager
	@Dependency(\.continuousClock) private var clock
	@Dependency(\.proPresenter) private var proPresenter
	@Shared(.configuration) private var configuration
	var onSnapshot: ((RecorderSnapshot) -> Void)?
	var onMeters: (([UUID: AudioLevels]) -> Void)?
	private(set) var snapshot = RecorderSnapshot()
	private var task: Task<Void, Never>?
	private var infoTasks: [UUID: (StreamSession, Task<Void, Never>)] = [:]
	private var infos: [UUID: StreamSessionInfo] = [:]
	private var meters: [UUID: (FrameSourceAudioMeter, Task<Void, Never>)] = [:]
	private var proxies: [UUID: RemotePreviewPublisher] = [:]
	private var previousMeters: [UUID: AudioLevels] = [:]
	private var dashboardActive = false
	private var instanceID: UUID?
	private var running = false
	private var storageRefresh = 0

	nonisolated init() {}

	func start(instanceID: UUID) {
		guard !running else { return }
		running = true
		self.instanceID = instanceID
		observe()
		let timer = clock.timer(interval: .milliseconds(100))
		task = Task { [weak self] in
			var tick = 0
			for await _ in timer {
				guard let self else { return }
				self.publishMeters()
				tick += 1
				if tick % 10 == 0 { self.refresh() }
			}
		}
	}

	func stop() {
		running = false; task?.cancel(); task = nil
		for (_, task) in infoTasks.values {
			task.cancel()
		}
		for (_, task) in meters.values {
			task.cancel()
		}
		for proxy in proxies.values {
			proxy.stop()
		}
		infoTasks = [:]; meters = [:]; proxies = [:]; infos = [:]
	}

	func setDashboardActive(_ active: Bool) {
		dashboardActive = active
		if !active {
			for (_, task) in meters.values {
				task.cancel()
			}
			meters = [:]; previousMeters = [:]
		}
		refresh()
	}

	private func observe() {
		guard running else { return }
		withObservationTracking { refresh() } onChange: { [weak self] in
			RunLoop.main.schedule { MainActor.assumeIsolated { self?.observe() } }
		}
	}

	func refresh() {
		let sources = manager.sources
		let ids = Set(sources.map(\.id))
		for id in infoTasks.keys where !ids.contains(id) {
			infoTasks.removeValue(forKey: id)?.1.cancel(); infos[id] = nil
		}
		for id in proxies.keys where !ids.contains(id) {
			proxies.removeValue(forKey: id)?.stop()
		}
		for id in meters.keys where !ids.contains(id) {
			meters.removeValue(forKey: id)?.1.cancel()
		}
		var value = RecorderSnapshot()
		value.state = manager.isStartingRecording ? .starting : manager.isStoppingRecording ? .stopping : manager.isActive ? .recording : .idle
		value.sectionName = manager.currentItemName
		value.recordingDirectory = manager.recordingDirectory.path(percentEncoded: false)
		value.fallbackDirectoryWarning = manager.shouldShowFallbackRecordingDirectoryWarning
		if storageRefresh == 0 || snapshot.recordingDirectory != value.recordingDirectory {
			do {
				let space = try DiskSpace.space(for: manager.recordingDirectory)
				value.storage = .init(availableBytes: space.availableCapacity, totalBytes: space.totalCapacity)
			} catch { value.storage = .init(error: error.localizedDescription) }
			storageRefresh = 60
		} else { value.storage = snapshot.storage; storageRefresh -= 1 }
		value.proPresenterEndpoint = configuration.proPresenter.url?.absoluteString
		if let client = proPresenter.client {
			switch client.watchStatus {
			case .waiting: value.proPresenterState = "Waiting to connect"
			case .watching: value.proPresenterState = "Connected"
			case let .failed(error): value.proPresenterState = error.localizedDescription
			}
		}
		value.sources = sources.map { source in
			if infoTasks[source.id]?.0 !== source.recorder {
				infoTasks.removeValue(forKey: source.id)?.1.cancel(); infos[source.id] = nil
				if let recorder = source.recorder {
					infoTasks[source.id] = (recorder, Task { [weak self] in
						for await info in recorder.infoPublisher {
							self?.infos[source.id] = info
						}
					})
				}
			}
			let hasAudio = source.frameSource?.hasAudio ?? source.connectionType.hasAudio
			let hasVideo = source.frameSource?.hasVideo ?? source.connectionType.hasVideo
			if !hasAudio || source.frameSource == nil { meters.removeValue(forKey: source.id)?.1.cancel() }
			if dashboardActive, hasAudio, let frameSource = source.frameSource, meters[source.id]?.0.source.id != frameSource.id {
				meters.removeValue(forKey: source.id)?.1.cancel()
				let meter = FrameSourceAudioMeter(source: frameSource)
				meters[source.id] = (meter, Task { await meter.start() })
			}
			var remote = RemoteSource(id: source.id, name: source.name)
			remote.hasAudio = hasAudio; remote.hasVideo = hasVideo; remote.isAvailable = source.frameSource != nil
			remote.audioAvailable = remote.isAvailable && hasAudio
			remote.videoAvailable = remote.isAvailable && hasVideo
			let info = infos[source.id]
			remote.health = info?.remoteHealth
			remote.duration = info?.duration.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 }
			remote.audio = previousMeters[source.id] ?? .init()
			remote.status = .init(isRecording: manager.isActive, isSourceAvailable: remote.isAvailable, expectsAudio: hasAudio, expectsVideo: hasVideo, info: remote.health)
			if case let .ndi(name) = source.connectionType {
				proxies.removeValue(forKey: source.id)?.stop()
				remote.preview = .directNDI(name: name)
			} else if hasVideo, let frameSource = source.frameSource, let instanceID {
				if proxies[source.id]?.sourceID != frameSource.id {
					proxies.removeValue(forKey: source.id)?.stop()
					proxies[source.id] = RemotePreviewPublisher(instanceID: instanceID, sourceID: source.id, source: frameSource)
				}
				if let name = proxies[source.id]?.name { remote.preview = .proxyNDI(name: name) }
			} else {
				proxies.removeValue(forKey: source.id)?.stop()
			}
			remote.aspectRatio = info?.videoAspectRatio ?? proxies[source.id]?.aspectRatio ?? snapshot.sources.first(where: { $0.id == source.id })?.aspectRatio ?? 16 / 9
			return remote
		}
		if snapshot != value { snapshot = value; onSnapshot?(value) }
	}

	private func publishMeters() {
		guard dashboardActive else { return }
		let current = meters.mapValues { AudioLevels(levels: $0.0.channelLevelsDB, peaks: $0.0.peakLevelsDB) }
		let changed = current.filter { previousMeters[$0.key] != $0.value }
		previousMeters = current
		if !changed.isEmpty { onMeters?(changed) }
	}
}
