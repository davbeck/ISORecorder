import Dependencies
import Foundation
import ISORecorderProtocol

/// Actor isolation makes history selection and live registration one atomic operation.
public actor LogStore {
	public static let shared = LogStore()
	private var sequence: UInt64 = 0
	private var entries: [LogEntry] = []
	private var subscribers: [UUID: AsyncStream<[LogEntry]>.Continuation] = [:]
	private let fileURL: (@Sendable () -> URL?)?
	private let date: DateGenerator

	public init(fileURL: (@Sendable () -> URL?)? = nil, date: DateGenerator = .init { Date() }) {
		self.fileURL = fileURL; self.date = date
	}

	public func append(timestamp: Date, level: LogLevel, message: String) {
		sequence += 1
		let entry = LogEntry(sequence: sequence, timestamp: timestamp, level: level, message: message)
		entries.append(entry)
		if entries.count > 500 { entries.removeFirst(entries.count - 500) }
		for continuation in subscribers.values {
			continuation.yield([entry])
		}
	}

	public func subscribe(currentFile: URL? = nil) throws -> AsyncStream<[LogEntry]> {
		let cutoff = date.now.addingTimeInterval(-300)
		if let url = currentFile ?? fileURL?(), entries.first?.timestamp ?? .distantFuture > cutoff,
		   let handle = try? FileHandle(forReadingFrom: url)
		{
			defer { try? handle.close() }
			let length = try handle.seekToEnd()
			try handle.seek(toOffset: length > 1_048_576 ? length - 1_048_576 : 0)
			let data = try handle.readToEnd() ?? Data()
			let parsed = Self.parseTail(data, cutoff: cutoff)
			let firstTimestamp = entries.first?.timestamp ?? .distantFuture
			let older = parsed.filter { $0.timestamp < firstTimestamp }
			// Re-sequence only before the first subscriber; active cursors never change.
			if subscribers.isEmpty, !older.isEmpty {
				let combined = Array((older + entries).suffix(500))
				entries = combined.map { entry in
					sequence += 1
					var value = entry; value.sequence = sequence; return value
				}
			}
		}
		let id = UUID()
		let (stream, continuation) = AsyncStream<[LogEntry]>.makeStream(bufferingPolicy: .bufferingNewest(500))
		continuation.yield(Array(entries.filter { $0.timestamp >= cutoff }.suffix(500)))
		subscribers[id] = continuation
		continuation.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
		return stream
	}

	private func remove(_ id: UUID) { subscribers[id] = nil }
	public var subscriberCount: Int { subscribers.count }
	static func parseTail(_ data: Data, cutoff: Date) -> [LogEntry] {
		var result: [LogEntry] = []
		for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
			let parts = line.split(separator: " ", maxSplits: 2)
			if parts.count == 3, let timestamp = try? Date(String(parts[0]), strategy: .iso8601),
			   let level = LogLevel(rawValue: String(parts[1].dropLast()))
			{
				if timestamp >= cutoff { result.append(.init(sequence: 0, timestamp: timestamp, level: level, message: String(parts[2]))) }
			} else if !result.isEmpty { result[result.count - 1].message += "\n\(line)" }
		}
		return Array(result.suffix(500))
	}
}
