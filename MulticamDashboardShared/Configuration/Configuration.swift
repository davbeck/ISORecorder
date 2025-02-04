import Sharing

public extension SharedKey where Self == FileStorageKey<Configuration>.Default {
	static var configuration: Self {
		Self[.configStorage(name: "config"), default: Configuration()]
	}
}

public struct Configuration: Codable, Equatable, Sendable {
	public var inputs: [Input] = []
	public var outputs: [Output] = []
	public var automationSources: [AutomationSource] = []

	public init(
		inputs: [Input] = [],
		outputs: [Output] = [],
		automationSources: [AutomationSource] = []
	) {
		self.inputs = inputs
		self.outputs = outputs
		self.automationSources = automationSources
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)

		inputs = try container.decode([Input].self, forKey: .inputs)
		outputs = try container.decode([Output].self, forKey: .outputs)
		automationSources = try container.decodeIfPresent([AutomationSource].self, forKey: .automationSources) ?? []
	}
}

public extension Configuration {
	mutating func newInput() -> Configuration.Input {
		var inputNumber = inputs.count + 1
		while inputs.contains(where: { $0.name == "Input \(inputNumber)" }) {
			inputNumber += 1
		}

		let input = Configuration.Input(name: "Input \(inputNumber)")
		inputs.append(input)

		return input
	}

	mutating func newOutput() -> Configuration.Output {
		let output = Configuration.Output()
		outputs.append(output)

		return output
	}

	mutating func newProPresenter() -> Configuration.AutomationSource {
		let source = Configuration.AutomationSource()
		automationSources.append(source)

		return source
	}

	subscript(input id: UUID) -> Configuration.Input? {
		get {
			inputs[id: id]
		}
		set {
			inputs[id: id] = newValue
		}
	}

	subscript(output id: UUID) -> Configuration.Output? {
		get {
			outputs[id: id]
		}
		set {
			outputs[id: id] = newValue
		}
	}

	subscript(automationSource id: UUID) -> Configuration.AutomationSource? {
		get {
			automationSources[id: id]
		}
		set {
			automationSources[id: id] = newValue
		}
	}
}
