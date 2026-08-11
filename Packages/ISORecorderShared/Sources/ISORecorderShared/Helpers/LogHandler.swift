import Dependencies
import Foundation
import OSLog
import Sentry

struct LogHandler {
	let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "app")
	let fileLogHandler: FileLogHandler?

	init(fileLogHandler: FileLogHandler? = FileLogHandler()) {
		self.fileLogHandler = fileLogHandler
	}

	enum Level: String {
		case debug
		case info
		case warning
		case error
	}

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
		Task {
			try? await fileLogHandler?.log(message, level: level)
		}
	}

	func log(_ message: String, level: Level) {
		oslog(message, level: level)

		sentry(message, level: level)

		file(message, level: level)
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

		SentrySDK.capture(error: error) { scope in
			if let message {
				let crumb = Breadcrumb()
				crumb.message = message
				scope.addBreadcrumb(crumb)
			}
		}
	}
}

actor FileLogHandler {
	let configDirectory: URL
	private let date: DateGenerator
	private let calendar: Calendar

	private var current: (
		fileHandle: FileHandle,
		nextFileStartsAt: Date,
	)?

	init(
		configDirectory: URL = URL.configDirectory,
		date: DateGenerator? = nil,
		calendar: Calendar? = nil,
	) {
		@Dependency(\.date) var dependencyDate
		@Dependency(\.calendar) var dependencyCalendar

		self.configDirectory = configDirectory
		self.date = date ?? dependencyDate
		self.calendar = calendar ?? dependencyCalendar
	}

	func log(_ message: String, level: LogHandler.Level) throws {
		let fileHandle: FileHandle
		if let current, current.nextFileStartsAt > date.now {
			fileHandle = current.fileHandle
		} else {
			let now = date.now

			let style = Date.ISO8601FormatStyle(timeZone: calendar.timeZone)
				.year().month().day()
			let logURL = configDirectory
				.appending(components: "logs", now.formatted(style))
				.appendingPathExtension("log")

			try? FileManager.default.createDirectory(
				at: logURL.deletingLastPathComponent(),
				withIntermediateDirectories: true,
			)

			if !FileManager.default.fileExists(atPath: logURL.path()) {
				FileManager.default.createFile(atPath: logURL.path(), contents: nil)
			}

			fileHandle = try FileHandle(forWritingTo: logURL)
			fileHandle.seekToEndOfFile()

			let tomorrow = calendar.date(byAdding: .init(day: 1), to: now) ?? (now + 24 * 60 * 60)
			let nextStart = calendar.startOfDay(for: tomorrow)

			self.current = (fileHandle, nextStart)
		}

		let entry = "\(date.now.formatted(.iso8601)) \(level.rawValue): \(message)\n"

		try fileHandle.write(contentsOf: Data(entry.utf8))
	}
}

let log = LogHandler(fileLogHandler: FileLogHandler(
	date: DateGenerator { Date() },
	calendar: .autoupdatingCurrent,
))
