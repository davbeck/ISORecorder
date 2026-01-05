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

	var recorders: [AnyHashable: StreamSession] { get }
	var sources: [any FrameSource] { get }
}

@MainActor
@Observable
final class RecordingManager: RecordingManagerProtocol {
	@ObservationIgnored
	@Shared(.configuration) private var configuration

	@ObservationIgnored
	private var proPresenterClientTask: Task<Void, Never>? {
		didSet {
			oldValue?.cancel()
		}
	}

	private var proPresenterClient: ProPresenterClient? {
		didSet {
			if let proPresenterClient {
				proPresenterClientTask = Task {
					await proPresenterClient.watchUpdates()
				}
			} else {
				proPresenterClientTask = nil
			}
		}
	}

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

	nonisolated init() {}

	deinit {
		proPresenterClientTask?.cancel()
	}

	func start() async {
		await authorize(.audio)
		await authorize(.video)

		self.trackProPresenterClients()
		self.trackIsActive()
		self.trackActiveItem()
	}

	func authorize(_ type: AVMediaType) async {
		let status = AVCaptureDevice.authorizationStatus(for: type)

		if status == .notDetermined {
			await AVCaptureDevice.requestAccess(for: type)
		}
	}

	func trackProPresenterClients() {
		self.proPresenterClient = withObservationTracking {
			configuration.proPresenter.url.map { ProPresenterClient(baseURL: $0) }
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.trackProPresenterClients()
				}
			}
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

	var recorders: [AnyHashable: StreamSession] = [:]

	var currentItemName: String {
		return
			proPresenterClient?.presentationCurrent?.presentation?.id.name ??
			proPresenterClient?.activePlaylist?.presentation?.item?.name ??
			""
	}

	var sources: [any FrameSource] {
		var frameSources: [any FrameSource] = []
		frameSources.append(contentsOf:
			configuration.ndiSourceNames
				.map { NDIFrameSource(player: NDIPlayer.player(for: $0)) }
		)
		frameSources.append(contentsOf:
			configuration.videoDeviceIDs.union(configuration.audioDeviceIDs)
				.compactMap { AVDeviceFrameSource(deviceID: $0) }
		)

		return frameSources
	}

	func startCapture() {
		let frameSources: [any FrameSource] = withObservationTracking {
			var frameSources: [any FrameSource] = []
			frameSources.append(contentsOf:
				configuration.ndiSourceNames
					.map { NDIFrameSource(player: NDIPlayer.player(for: $0)) }
			)
			frameSources.append(contentsOf:
				configuration.videoDeviceIDs.union(configuration.audioDeviceIDs)
					.compactMap { AVDeviceFrameSource(deviceID: $0) }
			)

			return frameSources
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.startCapture()
				}
			}
		}

		for recorder in recorders.values {
			if !frameSources.contains(where: { $0.sourceID == recorder.frameSource.sourceID }) {
				recorders.removeValue(forKey: recorder.frameSource.sourceID)
				Task {
					await recorder.stop()
				}
			}
		}
		for source in frameSources {
			if recorders[source.sourceID] == nil {
				let recorder = StreamSession(
					frameSource: source,
					activeItem: "\(currentItemName) \(source.name)"
				)
				recorders[source.sourceID] = recorder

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

	func trackActiveItem() {
		let activeItem = withObservationTracking {
			self.currentItemName
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.trackActiveItem()
				}
			}
		}

		Task {
			for recorder in recorders.values {
				do {
					try await recorder.update(activeItem: "\(activeItem) \(recorder.frameSource.name)")
				} catch {
					log.error("failed to update active item", error)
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

	private(set) var recorders: [AnyHashable: StreamSession] = [:]

	let sources: [any FrameSource]

	nonisolated init(sources: [any FrameSource] = []) {
		self.sources = sources
	}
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
