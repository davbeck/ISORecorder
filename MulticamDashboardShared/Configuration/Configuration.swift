public struct Configuration: Codable, Equatable {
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
