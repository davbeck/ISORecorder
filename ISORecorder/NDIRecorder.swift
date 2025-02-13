import Foundation
import IssueReporting
import OSLog

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "NDIRecorder")

final class NDIRecorder {
	let process = Process()
	let standardOutput = Pipe()
	let standardError = Pipe()
	let standardInput = Pipe()

	let inputName: String

	init(inputName: String) {
		self.inputName = inputName
	}

	deinit {
		try? self.stop()
	}

	struct ExecutableNotFoundError: Error {}

	func start() throws {
		process.standardOutput = standardOutput
		process.standardError = standardError
		process.standardInput = standardInput

		guard let executableURL = Bundle.main.url(forAuxiliaryExecutable: "Application.Mac.NDI.Recording") else {
			throw ExecutableNotFoundError()
		}
		process.executableURL = executableURL

//			/Library/NDI\ SDK\ for\ Apple/bin/Application.Mac.NDI.Recording -i "MEVO-N648P (MEVO-N648P)" -u "ndi://name=MEVO-N648P%20(Mevo-N648P)" -o Test/Library/NDI\ SDK\ for\ Apple/bin/Application.Mac.NDI.DirectoryService

		let date = Date.now.formatted(
			.verbatim(
				"\(year: .extended())-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twelveHour, hourCycle: .oneBased)).\(minute: .twoDigits).\(second: .twoDigits) \(dayPeriod: .conversational(.wide))",
				timeZone: .current,
				calendar: .current
			)
		)
		let outputURL = URL.moviesDirectory
			.appending(component: "Recordings")
			.appending(component: "\(inputName) \(date)")

		let inputName = inputName
		let outputPath = outputURL.path(percentEncoded: false)

		process.arguments = [
			"-i",
			inputName,
			"-o",
			outputPath,
		]
		logger.info("started recording of '\(inputName)' at '\(outputPath)'")

		try process.run()

		standardError.fileHandleForReading.readabilityHandler = { handle in
			guard let content = String(bytes: handle.availableData, encoding: .utf8) else { return }
			logger.warning("\(content)")
		}
		standardOutput.fileHandleForReading.readabilityHandler = { handle in
			guard let content = String(bytes: handle.availableData, encoding: .utf8) else { return }
			logger.info("\(content)")
		}
	}

	func stop() throws {
		try standardInput.fileHandleForWriting
			.write(contentsOf: Data("<exit/>\n".utf8))
	}

	func chop() throws {
		try standardInput.fileHandleForWriting
			.write(contentsOf: Data("<record_chop/>\n".utf8))
	}
}
