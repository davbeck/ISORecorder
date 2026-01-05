import OSLog
import Sentry
import Foundation

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "app")

private let logURL = URL.configDirectory
	.appending(components: "logs", Date.now.formatted(.iso8601.year().month().day()))
	.appendingPathExtension("log")

struct LogHandler {
	let fileHandle: FileHandle?

	init() {
		try? FileManager.default.createDirectory(
			at: logURL.deletingLastPathComponent(),
			withIntermediateDirectories: true
		)

		if !FileManager.default.fileExists(atPath: logURL.path()) {
			FileManager.default.createFile(atPath: logURL.path(), contents: nil)
		}

		fileHandle = try? FileHandle(forWritingTo: logURL)
		fileHandle?.seekToEndOfFile()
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
		try? fileHandle?.write(contentsOf: Data(Date.now.formatted(.iso8601).utf8))
		try? fileHandle?.write(contentsOf: Data(" ".utf8))
		try? fileHandle?.write(contentsOf: Data(level.rawValue.utf8))
		try? fileHandle?.write(contentsOf: Data(": ".utf8))
		try? fileHandle?.write(contentsOf: Data(message.utf8))
		try? fileHandle?.write(contentsOf: Data("\n".utf8))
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

let log = LogHandler()
