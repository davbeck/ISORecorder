import Cocoa
import MulticamDashboardShared
import OSLog
import ProPresenter
import Sharing

let logger = Logger()

@main
enum App {
	static func main() {
		let manager = RecordingManager()
		manager.start()

		RunLoop.main.run()
	}
}

@MainActor
final class RecordingManager {
	@Shared(.configuration) private var configuration

	private var proPresenterClientTasks: [Task<Void, Never>] = []
	private var proPresenterClients: [ProPresenterClient] = [] {
		didSet {
			for task in proPresenterClientTasks {
				task.cancel()
			}

			proPresenterClientTasks = proPresenterClients.map { client in
				Task {
					await client.watchUpdates()
				}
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
		for task in proPresenterClientTasks {
			task.cancel()
		}
	}

	func start() {
		self.trackProPresenterClients()
		self.trackIsActive()
	}

	func trackProPresenterClients() {
		let proPresenterClients = withObservationTracking {
			configuration.automationSources.compactMap { source -> ProPresenterClient? in
				guard let url = source.url else { return nil }
				return ProPresenterClient(baseURL: url)
			}
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.trackProPresenterClients()
				}
			}
		}

		self.proPresenterClients = proPresenterClients
	}

	func trackIsActive() {
		let isActive: Bool? = withObservationTracking {
			let isActive = proPresenterClients.contains(where: { $0.captureStatus?.status == .active })
			if !isActive && proPresenterClients.contains(where: { $0.captureStatus == nil }) {
				// if not all statuses have been loaded, don't turn off recording
				return nil
			} else {
				return isActive
			}
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.trackIsActive()
				}
			}
		}

		if let isActive {
			self.isActive = isActive
		}
	}

	var recorders: [NDIRecorder] = []

	func startCapture() {
		let inputs = withObservationTracking {
			configuration.inputs.filter { $0.enableISORecording }
		} onChange: { [weak self] in
			guard let self else { return }
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self.startCapture()
				}
			}
		}

		recorders.removeAll(where: { recorder in
			if !inputs.contains(where: { $0.ndiSourceName == recorder.input.ndiSourceName }) {
				recorder.stop()
				return true
			} else {
				return false
			}
		})
		for input in inputs {
			if !recorders.contains(where: { $0.input.ndiSourceName == input.ndiSourceName }) {
				let recorder = NDIRecorder(input: input)
				recorder.start()
				recorders.append(recorder)
			}
		}
	}

	func stopCapture() {
		for recorder in recorders {
			recorder.stop()
		}
		recorders.removeAll()
	}
}
