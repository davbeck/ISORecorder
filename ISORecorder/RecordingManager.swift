import Cocoa
import IssueReporting
import NDI
import OSLog
import ProPresenter
import Sharing

@MainActor
@Observable
final class RecordingManager {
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

	init() {}

	deinit {
		proPresenterClientTask?.cancel()
	}

	func start() {
		self.trackProPresenterClients()
		self.trackIsActive()
		self.trackActiveItem()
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
			if let status = proPresenterClient?.captureStatus?.status {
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

	var recorders: [String: StreamSession] = [:]
	
	var currentItemName: String {
		proPresenterClient?.activePlaylist?.presentation?.item?.name ?? ""
	}

	func startCapture() {
		let inputs = withObservationTracking {
			configuration.ndiSourceNames
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.startCapture()
				}
			}
		}

		for recorder in recorders.values {
			if !inputs.contains(recorder.player.sourceName) {
				recorders.removeValue(forKey: recorder.player.sourceName)
				Task {
					await recorder.stop()
				}
			}
		}
		for input in inputs {
			if recorders[input] == nil {
				let recorder = StreamSession(
					player: NDIPlayer.player(for: input),
					activeItem: "\(currentItemName) \(input)"
				)
				recorders[input] = recorder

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
					try await recorder.update(activeItem: "\(activeItem) \(recorder.player.sourceName)")
				} catch {
					print("failed to update active item \(error)")
				}
			}
		}
	}
}
