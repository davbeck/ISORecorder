import Dependencies
import DependenciesAdditions
import FileMonitor
import Foundation
import OSLog
import ProPresenter

@MainActor
@Observable
public final class ConfigurationManager {
	@ObservationIgnored
	@Dependency(\.continuousClock) private var clock

	@ObservationIgnored
	@Dependency(\.logger) private var logger

	public let url: URL

	public private(set) var hasLoaded = false
	public private(set) var loadingError: Error?
	public private(set) var configuration: Configuration = .init() {
		didSet {
			guard configuration != oldValue else { return }
			setNeedsSave()
		}
	}

	public subscript(input id: UUID) -> Configuration.Input? {
		get {
			configuration.inputs[id: id]
		}
		set {
			configuration.inputs[id: id] = newValue
		}
	}

	public subscript(output id: UUID) -> Configuration.Output? {
		get {
			configuration.outputs[id: id]
		}
		set {
			configuration.outputs[id: id] = newValue
		}
	}

	public subscript(automationSource id: UUID) -> Configuration.AutomationSource? {
		get {
			configuration.automationSources[id: id]
		}
		set {
			configuration.automationSources[id: id] = newValue
		}
	}

	private var saveTask: Task<Void, Never>?

	public static let liveValue: ConfigurationManager = .init(directory: .configDirectory)

	public convenience init(directory: URL) {
		self.init(url: directory.appending(component: "config.json"))
	}

	public init(url: URL) {
		self.url = url
	}

	public func load() async throws {
		guard !hasLoaded else { return }

		let url = self.url
		
		let decoder = JSONDecoder()
		decoder.allowsJSON5 = true

		do {
			let (data, _) = try await URLSession.shared.data(from: url)

			self.configuration = try await Task.detached {
				try decoder.decode(Configuration.self, from: data)
			}.value

			hasLoaded = true
		} catch CocoaError.fileReadNoSuchFile, URLError.fileDoesNotExist {
			logger.error("file does not exist, ignoring")
			hasLoaded = true
		} catch {
			assertionFailure("failed to load config \(error)")
		}

		let monitor = try FileMonitor(directory: url.deletingLastPathComponent())
		try monitor.start()
		for await event in monitor.stream {
			print("\(event)")
			
			switch event {
			case let .changed(file: changedURL):
				guard changedURL.path(percentEncoded: false) == url.path(percentEncoded: false) else { continue }
				print("Config file updated")
				
				do {
					let (data, _) = try await URLSession.shared.data(from: url)
					self.configuration = try await Task.detached {
						try decoder.decode(Configuration.self, from: data)
					}.value
				} catch {
					logger.error("failed to read updated config \(error)")
				}
			default:
				break
			}
		}
	}

	public func setNeedsSave() {
		guard saveTask == nil else { return }

		saveTask = Task {
			await self.save()
		}
	}

	public func save() async {
		defer { saveTask = nil }
		let configuration = self.configuration

		do {
			try await Task.detached {
				let encoder = JSONEncoder()
				encoder.outputFormatting = [.prettyPrinted]
				let data = try encoder.encode(configuration)
				try data.write(to: self.url)
			}.value
		} catch {
			assertionFailure("failed to save \(error)")
		}
	}

	public func newInput() -> Configuration.Input {
		var inputNumber = configuration.inputs.count + 1
		while configuration.inputs.contains(where: { $0.name == "Input \(inputNumber)" }) {
			inputNumber += 1
		}

		let input = Configuration.Input(name: "Input \(inputNumber)")
		configuration.inputs.append(input)

		return input
	}

	public func newOutput() -> Configuration.Output {
		let output = Configuration.Output()
		configuration.outputs.append(output)

		return output
	}

	public func newProPresenter() -> Configuration.AutomationSource {
		let source = Configuration.AutomationSource()
		configuration.automationSources.append(source)

		return source
	}
}

public extension ConfigurationManager {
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

public extension URL {
	static let configDirectory: URL = {
		let url = URL.applicationSupportDirectory
			.appending(component: "co.davidbeck.MulticamDashboard")

		do {
			try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
		} catch {
			fatalError("failed to create config directory \(error)")
		}

		Logger().info("configDirectory: \(url.path())")

		return url
	}()

	static let previewConfigDirectory: URL = {
		let url = URL.temporaryDirectory
			.appending(component: "co.davidbeck.MulticamDashboard")

		try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

		return url
	}()
}
