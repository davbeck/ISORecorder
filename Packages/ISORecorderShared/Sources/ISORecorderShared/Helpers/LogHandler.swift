import Dependencies
import Foundation
import ISORecorderProtocol
import OSLog
import Sentry

private let isRunningTests = ProcessInfo.processInfo.processName == "xctest"

struct LogHandler {
	let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "app")
	let fileLogHandler: FileLogHandler?
	private let fileLogDestination: FileLogDestination?

	init(
		fileLogHandler: FileLogHandler? = nil,
		fileLogDestination: FileLogDestination? = nil,
	) {
		self.fileLogHandler = fileLogHandler
		self.fileLogDestination = fileLogDestination
	}

	typealias Level = LogLevel

	private func oslog(_ message: String, level: Level) {
		switch level {
		case .debug:
			logger.debug("\(message, privacy: .public)")
		case .info:
			logger.info("\(message, privacy: .public)")
		case .warning:
			logger.warning("\(message, privacy: .public)")
		case .error:
			logger.error("\(message, privacy: .public)")
		}
	}

	private func sentry(_ message: String, level: Level) {
		guard !isRunningTests else { return }

		let crumb = Breadcrumb()
		switch level {
		case .debug:
			crumb.level = SentryLevel.debug
		case .info:
			crumb.level = SentryLevel.info
		case .warning:
			crumb.level = SentryLevel.warning
		case .error:
			crumb.level = SentryLevel.error
		}
		crumb.message = message
		SentrySDK.addBreadcrumb(crumb)
	}

	private func file(_ message: String, level: Level) {
		let timestamp = Date()
		Task {
			await LogStore.shared.append(timestamp: timestamp, level: level, message: message)
			do {
				try await fileLogHandler?.log(message, level: level)
			} catch {
				logger.error("Failed to write file log: \(error, privacy: .public)")
			}
		}
	}

	func log(_ message: String, level: Level) {
		oslog(message, level: level)

		sentry(message, level: level)

		file(message, level: level)
	}

	func setRecordingDirectory(_ recordingDirectory: URL) {
		fileLogDestination?.recordingDirectory.setValue(recordingDirectory)
	}

	func debug(_ message: String) {
		#if DEBUG
			self.log(message, level: .debug)
		#endif
	}

	func info(_ message: String) {
		self.log(message, level: .info)
	}

	func warning(_ message: String) {
		self.log(message, level: .warning)
	}

	func error(_ message: String) {
		self.log(message, level: .error)
	}

	func error(_ error: Error) {
		self.error(nil, error)
	}

	func error(_ message: String? = nil, _ error: Error) {
		let content: String
		if let message {
			content = "\(message) \(error)"
		} else {
			content = String(describing: error)
		}

		oslog(content, level: .error)
		file(content, level: .error)
		guard !isRunningTests else { return }

		SentrySDK.capture(error: error) { scope in
			if let message {
				let crumb = Breadcrumb()
				crumb.message = message
				scope.addBreadcrumb(crumb)
			}
		}
	}
}

final class FileLogDestination: Sendable {
	let recordingDirectory: LockIsolated<URL>

	init(recordingDirectory: URL) {
		self.recordingDirectory = LockIsolated(recordingDirectory)
	}
}

actor FileLogHandler {
	private let recordingDirectory: @Sendable () -> URL
	private let date: DateGenerator
	private let calendar: Calendar

	private var current: (
		fileHandle: FileHandle,
		url: URL,
		nextFileStartsAt: Date,
	)?

	init(
		recordingDirectory: @escaping @Sendable () -> URL,
		date: DateGenerator? = nil,
		calendar: Calendar? = nil,
	) {
		@Dependency(\.date) var dependencyDate
		@Dependency(\.calendar) var dependencyCalendar

		self.recordingDirectory = recordingDirectory
		self.date = date ?? dependencyDate
		self.calendar = calendar ?? dependencyCalendar
	}

	func log(_ message: String, level: LogHandler.Level) throws {
		let now = date.now
		let style = Date.ISO8601FormatStyle(timeZone: calendar.timeZone)
			.year().month().day()
		let logURL = recordingDirectory()
			.appending(component: now.formatted(style))
			.appending(component: ".ISORecorder.log")

		let fileHandle: FileHandle
		if let current, current.url == logURL, current.nextFileStartsAt > now {
			fileHandle = current.fileHandle
		} else {
			try? current?.fileHandle.close()
			try FileManager.default.createDirectory(
				at: logURL.deletingLastPathComponent(),
				withIntermediateDirectories: true,
			)

			if !FileManager.default.fileExists(atPath: logURL.path()) {
				guard FileManager.default.createFile(atPath: logURL.path(), contents: nil) else {
					throw CocoaError(.fileWriteUnknown)
				}
			}

			fileHandle = try FileHandle(forWritingTo: logURL)
			fileHandle.seekToEndOfFile()

			let tomorrow = calendar.date(byAdding: .init(day: 1), to: now) ?? (now + 24 * 60 * 60)
			let nextStart = calendar.startOfDay(for: tomorrow)

			self.current = (fileHandle, logURL, nextStart)
		}

		let entry = "\(now.formatted(.iso8601)) \(level.rawValue): \(message)\n"

		try fileHandle.write(contentsOf: Data(entry.utf8))
	}
}

private let fileLogDestination = FileLogDestination(
	recordingDirectory: Configuration.defaultRecordingDirectoryURL,
)

private let liveFileLogHandler: FileLogHandler? = if isRunningTests {
	nil
} else {
	FileLogHandler(
		recordingDirectory: { fileLogDestination.recordingDirectory.value },
		date: DateGenerator { Date() },
		calendar: .autoupdatingCurrent,
	)
}

func currentLogFileURL() -> URL? {
	guard !isRunningTests else { return nil }
	let day = Date().formatted(Date.ISO8601FormatStyle(timeZone: .autoupdatingCurrent).year().month().day())
	return fileLogDestination.recordingDirectory.value.appending(component: day).appending(component: ".ISORecorder.log")
}

let log = LogHandler(
	fileLogHandler: liveFileLogHandler,
	fileLogDestination: fileLogDestination,
)
