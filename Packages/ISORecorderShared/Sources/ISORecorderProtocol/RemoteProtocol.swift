import Foundation

public enum RemoteProtocol {
	public static let version = 1
	public static let serviceType = "_isorecorder._tcp"
	public static let httpPort: UInt16 = 8765
	public static let maximumMessageBytes = 1_048_576
}

public struct ProtocolVersions: Codable, Equatable, Sendable {
	public var minimum: Int
	public var maximum: Int
	public init(minimum: Int = 1, maximum: Int = 1) {
		self.minimum = minimum
		self.maximum = maximum
	}

	public func supports(_ version: Int) -> Bool { minimum <= version && version <= maximum }
}

public struct RemoteIdentity: Codable, Equatable, Sendable {
	public var id: UUID
	public var name: String
	public var appVersion: String
	public var buildVersion: String
	public var versions: ProtocolVersions
	public init(id: UUID, name: String, appVersion: String, buildVersion: String, versions: ProtocolVersions = .init()) {
		self.id = id
		self.name = name
		self.appVersion = appVersion
		self.buildVersion = buildVersion
		self.versions = versions
	}
}

public enum RecordingState: String, Codable, Sendable {
	case idle, starting, recording, stopping
	public var isTransitioning: Bool { self == .starting || self == .stopping }
}

public enum PreviewDescriptor: Codable, Equatable, Sendable {
	case directNDI(name: String)
	case proxyNDI(name: String)
	case none
	public var sourceName: String? {
		switch self {
		case let .directNDI(name), let .proxyNDI(name): name
		case .none: nil
		}
	}
}

public enum RecordingTrackState: String, Codable, Sendable {
	case waiting, recording, failed
}

public struct RecordingHealth: Codable, Equatable, Sendable {
	public var audioState: RecordingTrackState = .waiting
	public var videoState: RecordingTrackState = .waiting
	public var hasAudioGaps = false
	public var hasVideoGaps = false
	public var wasInterrupted = false
	public var droppedAudioFrameCount = 0
	public var droppedVideoFrameCount = 0
	public var finalizationFailureCount = 0
	public init() {}
}

public struct AudioLevels: Codable, Equatable, Sendable {
	public var levels: [Float?]
	public var peaks: [Float?]
	public init(levels: [Float?] = [], peaks: [Float?] = []) {
		self.levels = levels
		self.peaks = peaks
	}
}

public struct RemoteSource: Codable, Equatable, Identifiable, Sendable {
	public var id: UUID
	public var name: String
	public var hasAudio = false
	public var hasVideo = false
	public var audioAvailable = false
	public var videoAvailable = false
	public var isAvailable = false
	public var duration: Double?
	public var status: SourceRecordingStatus = .idle
	public var health: RecordingHealth?
	public var preview: PreviewDescriptor = .none
	public var aspectRatio: Double = 16 / 9
	public var audio: AudioLevels = .init()
	public init(id: UUID, name: String) { self.id = id; self.name = name }
}

public struct StorageState: Codable, Equatable, Sendable {
	public var availableBytes: Int64?
	public var totalBytes: Int64?
	public var error: String?
	public init(availableBytes: Int64? = nil, totalBytes: Int64? = nil, error: String? = nil) {
		self.availableBytes = availableBytes; self.totalBytes = totalBytes; self.error = error
	}
}

public struct RecorderSnapshot: Codable, Equatable, Sendable {
	public var state: RecordingState = .idle
	public var sectionName = ""
	public var recordingDirectory = ""
	public var fallbackDirectoryWarning = false
	public var storage: StorageState = .init()
	public var proPresenterEndpoint: String?
	public var proPresenterState = "Disconnected"
	public var sources: [RemoteSource] = []
	public init() {}
}

/// An incremental update replaces only changed sources; ordering is always authoritative.
public struct RecorderUpdate: Codable, Equatable, Sendable {
	public var recorder: RecorderSnapshot
	public var sourceOrder: [UUID]
	public var changedSources: [RemoteSource]
	public init(previous: RecorderSnapshot, current: RecorderSnapshot) {
		recorder = current
		recorder.sources = []
		sourceOrder = current.sources.map(\.id)
		changedSources = current.sources.filter { source in previous.sources.first(where: { $0.id == source.id }) != source }
	}

	public func applying(to snapshot: RecorderSnapshot) -> RecorderSnapshot {
		var result = recorder
		let sources = Dictionary(uniqueKeysWithValues: snapshot.sources.map { ($0.id, $0) })
		let changes = Dictionary(uniqueKeysWithValues: changedSources.map { ($0.id, $0) })
		result.sources = sourceOrder.compactMap { changes[$0] ?? sources[$0] }
		return result
	}
}

public enum RemoteCommand: Codable, Equatable, Sendable {
	case setRecordingActive(Bool)
	case setSectionName(String)
	case chop
	case subscribeLogs
	case unsubscribeLogs
	case requestSnapshot
}

public struct CommandResult: Codable, Equatable, Sendable {
	public var error: String?
	public var succeeded: Bool { error == nil }
	public init(error: String? = nil) { self.error = error }
}

public enum LogLevel: String, Codable, CaseIterable, Sendable {
	case debug, info, warning, error
}

public struct LogEntry: Codable, Equatable, Identifiable, Sendable {
	public var sequence: UInt64
	public var timestamp: Date
	public var level: LogLevel
	public var message: String
	public var id: UInt64 { sequence }
	public init(sequence: UInt64, timestamp: Date, level: LogLevel, message: String) {
		self.sequence = sequence; self.timestamp = timestamp; self.level = level; self.message = message
	}

	public var text: String { "\(timestamp.formatted(.iso8601)) \(level.rawValue): \(message)" }
}

public struct ProcessMetrics: Codable, Equatable, Sendable {
	public var memoryBytes: UInt64
	public var cpuPercent: Double
	public init(memoryBytes: UInt64, cpuPercent: Double) { self.memoryBytes = memoryBytes; self.cpuPercent = cpuPercent }
	public static func cpuPercent(cpuDelta: Double, wallDelta: Double) -> Double {
		wallDelta > 0 ? max(0, cpuDelta / wallDelta * 100) : 0
	}
}

public enum RemotePayload: Codable, Equatable, Sendable {
	case hello(RemoteIdentity)
	case snapshot(RecorderSnapshot)
	case update(RecorderUpdate)
	case meters([UUID: AudioLevels])
	case command(RemoteCommand)
	case response(CommandResult)
	case logs([LogEntry])
	case metrics(ProcessMetrics)
	case failure(String)
	public var kind: String {
		switch self {
		case .hello: "hello"
		case .snapshot: "snapshot"
		case .update: "update"
		case .meters: "meters"
		case .command: "command"
		case .response: "response"
		case .logs: "logs"
		case .metrics: "metrics"
		case .failure: "failure"
		}
	}
}

public struct RemoteEnvelope: Codable, Equatable, Sendable {
	public var version: Int
	public var kind: String
	public var id: UUID
	public var requestID: UUID?
	public var revision: UInt64
	public var payload: RemotePayload
	public init(_ payload: RemotePayload, id: UUID = UUID(), requestID: UUID? = nil, revision: UInt64 = 0, version: Int = RemoteProtocol.version) {
		self.version = version; kind = payload.kind; self.id = id; self.requestID = requestID; self.revision = revision; self.payload = payload
	}

	public func encoded() throws -> Data { try JSONEncoder().encode(self) }
	public static func decode(_ data: Data) throws -> Self {
		guard data.count <= RemoteProtocol.maximumMessageBytes else { throw RemoteProtocolError.messageTooLarge }
		let envelope = try JSONDecoder().decode(Self.self, from: data)
		guard envelope.version == RemoteProtocol.version else { throw RemoteProtocolError.incompatibleVersion }
		guard envelope.kind == envelope.payload.kind else { throw RemoteProtocolError.invalidMessage }
		return envelope
	}
}

public enum RemoteProtocolError: Error, LocalizedError, Equatable {
	case incompatibleVersion, invalidMessage, messageTooLarge, disconnected
	public var errorDescription: String? {
		switch self {
		case .incompatibleVersion: "These app versions can’t connect. Update ISORecorder and ISORemote."
		case .invalidMessage: "The recorder sent an invalid message."
		case .messageTooLarge: "The remote message exceeded the connection limit."
		case .disconnected: "The recorder disconnected. Reconnect to use controls."
		}
	}
}

public struct RemoteState: Sendable {
	public private(set) var snapshot: RecorderSnapshot?
	public private(set) var revision: UInt64 = 0
	public private(set) var needsSnapshot = true
	public init() {}
	public mutating func clearMeters() {
		guard var snapshot else { return }
		for index in snapshot.sources.indices {
			snapshot.sources[index].audio = .init()
		}
		self.snapshot = snapshot
	}

	@discardableResult
	public mutating func receive(_ envelope: RemoteEnvelope) -> Bool {
		switch envelope.payload {
		case let .snapshot(snapshot):
			self.snapshot = snapshot; revision = envelope.revision; needsSnapshot = false
		case let .update(update):
			guard !needsSnapshot, let snapshot, envelope.revision == revision + 1 else { needsSnapshot = true; return false }
			self.snapshot = update.applying(to: snapshot); revision = envelope.revision
		case let .meters(meters):
			guard !needsSnapshot, envelope.revision == revision else { return false }
			guard var snapshot else { return false }
			for index in snapshot.sources.indices {
				if let levels = meters[snapshot.sources[index].id] { snapshot.sources[index].audio = levels }
			}
			self.snapshot = snapshot
		default: break
		}
		return true
	}
}
