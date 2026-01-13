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

	var isActive: Bool { get nonmutating set }

	var currentItemName: String { get nonmutating set }

	var sources: [SourceManager] { get }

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

	private var isProPresenterActive: Bool? {
		didSet {
			guard isProPresenterActive != oldValue else { return }
			if let isProPresenterActive {
				self.isActive = isProPresenterActive
			}
		}
	}

	var isActive = false {
		didSet {
			guard isActive != oldValue else { return }
			if isActive {
				startCapture()
			} else {
				stopCapture()
			}
		}
	}

	var proPresenterClient: ProPresenterClient? {
		proPresenter.client
	}

	nonisolated init() {}

	func start() async {
		await authorize(.audio)
		await authorize(.video)

		self.trackIsActive()
		self.trackProPresenterItem()
		self.trackActiveItem()
	}

	func authorize(_ type: AVMediaType) async {
		let status = AVCaptureDevice.authorizationStatus(for: type)

		if status == .notDetermined {
			await AVCaptureDevice.requestAccess(for: type)
		}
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

	private var recorders: [Source.ID: StreamSession] = [:]
	private var connections: [ConnectionID: any FrameSource] = [:]
	var sources: [SourceManager] {
		let configSources = configuration.sources
		let configSourceIDs = configSources.map(\.connectionType)

		connections = connections.filter { configSourceIDs.contains($0.key) }

		let sources = configSources.compactMap { source -> SourceManager? in
			let recorder = self.recorders[source.id]

			if let frameSource = connections[source.connectionType] {
				return SourceManager(config: source, frameSource: frameSource, recorder: recorder)
			} else {
				guard let frameSource = self.createFrameSource(for: source) else { return nil }
				connections[source.connectionType] = frameSource

				return SourceManager(config: source, frameSource: frameSource, recorder: recorder)
			}
		}

		return sources
	}

	private func createFrameSource(for source: Source) -> (any FrameSource)? {
		switch source.connectionType {
		case let .ndi(name):
			return NDIFrameSource(
				player: NDIPlayer.player(for: name)
			)
		case let .videoDevice, .audioDevice:
			return AVDeviceFrameSource(
				source: source
			)
		}
	}

	func startCapture() {
		let sources = withObservationTracking {
			self.sources
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.startCapture()
				}
			}
		}

		let connectionIDs = sources.map { $0.connectionType }

		// stop and remove recorders no longer being tracked
		for (sourceID, recorder) in recorders {
			if !sources.contains(where: { $0.id == sourceID && $0.connectionType == recorder.connectionID }) {
				recorders.removeValue(forKey: sourceID)
				Task {
					await recorder.stop()
				}
			}
		}

		for source in sources {
			if recorders[source.id] == nil {
				let recorder = StreamSession(
					connectionID: source.connectionType,
					frameSource: source.frameSource,
					activeItem: ""
				)
				recorders[source.id] = recorder

				Task {
					await recorder.start()
				}
			}
		}
	}

	func stopCapture() {
		for recorder in recorders.values {
			Task {
				await recorder.stop()
			}
		}
		recorders.removeAll()
	}

	func trackProPresenterItem() {
		let activeItem = withObservationTracking {
			self.proPresenterClient?.presentationCurrent?.presentation?.id.name ??
				self.proPresenterClient?.activePlaylist?.presentation?.item?.name
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.trackProPresenterItem()
				}
			}
		}

		if let activeItem {
			self.currentItemName = activeItem
		}
	}

	func trackActiveItem() {
		withObservationTracking {
			let sources = self.configuration.sources

			for (sourceID, recorder) in recorders {
				guard let source = sources.first(where: { $0.id == sourceID }) else { continue }

				let activeItem: String = [
					currentItemName,
					source.name,
				]
				.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
				.joined(separator: " ")

				Task {
					do {
						try await recorder.update(activeItem: activeItem)
					} catch {
						log.error("failed to update active item", error)
					}
				}
			}

		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.trackActiveItem()
				}
			}
		}
	}

	func chop() {
		for (sourceID, recorder) in recorders {
			Task {
				do {
					try await recorder.chop()
				} catch {
					log.error("failed to chop \(sourceID)", error)
				}
			}
		}
	}
}

@MainActor
@Observable
final class RecordingManagerMock: RecordingManagerProtocol {
	func start() async {}

	var isActive: Bool = false

	var currentItemName: String = ""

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
