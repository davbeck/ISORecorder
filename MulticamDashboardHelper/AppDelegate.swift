import Cocoa
import MulticamDashboardShared
import OSLog
import ProPresenter

let logger = Logger()

@main
enum App {
	static func main() {
		let configurationManager = ConfigurationManager.liveValue

		Task {
			while !Task.isCancelled {
				do {
					try await configurationManager.load()
					logger.info("launching helper: \(String(describing: configurationManager.configuration))")
				} catch {
					logger.error("failed to load helper: \(error)")
				}
			}
		}

		let manager = RecordingManager(configurationManager: configurationManager)
		manager.startWatching()

		dispatchMain()
	}
}

@MainActor
final class RecordingManager {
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

	let configurationManager: ConfigurationManager
	init(configurationManager: ConfigurationManager) {
		self.configurationManager = configurationManager
	}

	deinit {
		for task in proPresenterClientTasks {
			task.cancel()
		}
	}

	func startWatching() {
		let proPresenterClients = withObservationTracking {
			configurationManager.configuration.automationSources.compactMap { source -> ProPresenterClient? in
				guard let url = source.url else { return nil }
				return ProPresenterClient(baseURL: url)
			}
		} onChange: { [weak self] in
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self?.startWatching()
				}
			}
		}

		self.proPresenterClients = proPresenterClients
	}

	func updateCaptureStatus() {
		let isActive: Bool? = withObservationTracking {
			let isActive = proPresenterClients.contains(where: { $0.captureStatus?.status == .active })
			if !isActive && proPresenterClients.contains(where: { $0.captureStatus == nil }) {
				// if not all statuses have been loaded, don't turn off recording
				return nil
			} else {
				return isActive
			}
		} onChange: { [weak self] in
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self?.updateCaptureStatus()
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
			configurationManager.configuration.inputs
		} onChange: { [weak self] in
			RunLoop.main.schedule {
				MainActor.assumeIsolated {
					self?.startCapture()
				}
			}
		}

		for (index, recorder) in zip(recorders.indices, recorders) {
			if !inputs.contains(where: { $0.ndiSourceName == recorder.input.ndiSourceName }) {
				recorder.stop()
				recorders.remove(at: index)
			}
		}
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
