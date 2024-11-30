import Dependencies
import Foundation

@MainActor
@Observable
final class ConfigurationManager {
	let url: URL

	private(set) var hasLoaded = false
	private(set) var loadingError: Error?
	private(set) var configuration: Configuration = .init() {
		didSet {
			setNeedsSave()
		}
	}

	subscript(input id: UUID) -> Configuration.Input? {
		get {
			configuration.inputs[id: id]
		}
		set {
			configuration.inputs[id: id] = newValue
		}
	}

	subscript(output id: UUID) -> Configuration.Output? {
		get {
			configuration.outputs[id: id]
		}
		set {
			configuration.outputs[id: id] = newValue
		}
	}

	private var saveTask: Task<Void, Never>?

	convenience init(directory: URL) {
		self.init(url: directory.appending(component: "config.json"))
	}

	init(url: URL) {
		self.url = url
	}

	func load() async {
		guard !hasLoaded else { return }

		let url = self.url

		do {
			let (data, _) = try await URLSession.shared.data(from: url)

			self.configuration = try await Task.detached {
				try JSONDecoder().decode(Configuration.self, from: data)
			}.value

			hasLoaded = true
		} catch CocoaError.fileReadNoSuchFile, URLError.fileDoesNotExist {
			print("file does not exist, ignoring")
			hasLoaded = true
		} catch {
			assertionFailure("failed to load config \(error)")
		}
	}

	func setNeedsSave() {
		guard saveTask == nil else { return }

		saveTask = Task {
			await self.save()
		}
	}

	func save() async {
		defer { saveTask = nil }
		let configuration = self.configuration

		do {
			try await Task.detached {
				let data = try JSONEncoder().encode(configuration)
				try data.write(to: self.url)
			}.value
		} catch {
			assertionFailure("failed to save \(error)")
		}
	}

	func newInput() -> Configuration.Input {
		let input = Configuration.Input()
		configuration.inputs.append(input)

		return input
	}

	func newOutput() -> Configuration.Output {
		let output = Configuration.Output()
		configuration.outputs.append(output)

		return output
	}
}

extension ConfigurationManager {
	static let preview = {
		let manager = ConfigurationManager(directory: .previewConfigDirectory)

		manager.hasLoaded = true
		manager.configuration = .init(
			inputs: [
				.init(name: "Full Stage"),
				.init(name: "Speaker"),
			],
			outputs: [
				.init(name: "Main"),
				.init(name: "Vertical"),
				.init(name: "Side"),
			]
		)

		return manager
	}()
}

extension URL {
	static let configDirectory: URL = {
		let url = URL.applicationSupportDirectory
			.appending(component: Bundle.main.bundleIdentifier ?? "MulticamDashboard")

		do {
			try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
		} catch {
			fatalError("failed to create config directory \(error)")
		}

		return url
	}()

	static let previewConfigDirectory: URL = {
		let url = URL.temporaryDirectory
			.appending(component: Bundle.main.bundleIdentifier ?? "MulticamDashboard")

		try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

		return url
	}()
}
