import Dependencies
import Foundation
import Testing
@testable import ISORecorderShared

@Suite("FileLogHandler")
struct FileLogHandlerTests {
	let tempDirectory: URL

	init() throws {
		tempDirectory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
	}

	@Test func createsHiddenLogFileInRecordingDayDirectory() async throws {
		let fixedDate = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14

		try await withDependencies {
			$0.date = DateGenerator { fixedDate }
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("Test message", level: .info)
		}

		let logFile = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		#expect(FileManager.default.fileExists(atPath: logFile.path()))
		#expect(try logFile.resourceValues(forKeys: [.isHiddenKey]).isHidden == true)
	}

	@Test func switchesToNewRecordingDirectory() async throws {
		let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
		let firstDirectory = tempDirectory.appending(component: "first")
		let secondDirectory = tempDirectory.appending(component: "second")
		let destination = LockIsolated(firstDirectory)

		try await withDependencies {
			$0.date = DateGenerator { fixedDate }
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { destination.value })

			try await handler.log("First destination", level: .info)
			destination.setValue(secondDirectory)
			try await handler.log("Second destination", level: .info)
		}

		let firstLog = firstDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let secondLog = secondDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		#expect(try String(contentsOf: firstLog, encoding: .utf8).contains("First destination"))
		#expect(try String(contentsOf: secondLog, encoding: .utf8).contains("Second destination"))
	}

	@Test func writesLogEntryWithCorrectFormat() async throws {
		let fixedDate = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14T22:13:20Z

		try await withDependencies {
			$0.date = DateGenerator { fixedDate }
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("Test message", level: .info)
		}

		let logFile = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let content = try String(contentsOf: logFile, encoding: .utf8)

		#expect(content.contains("info: Test message"))
		#expect(content.contains("2023-11-14"))
	}

	@Test func appendsMultipleMessagesToSameFile() async throws {
		let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

		try await withDependencies {
			$0.date = DateGenerator { fixedDate }
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("First message", level: .info)
			try await handler.log("Second message", level: .warning)
			try await handler.log("Third message", level: .error)
		}

		let logFile = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let content = try String(contentsOf: logFile, encoding: .utf8)
		let lines = content.components(separatedBy: "\n").filter { !$0.isEmpty }

		#expect(lines.count == 3)
		#expect(lines[0].contains("info: First message"))
		#expect(lines[1].contains("warning: Second message"))
		#expect(lines[2].contains("error: Third message"))
	}

	@Test func writesAllLogLevels() async throws {
		let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

		try await withDependencies {
			$0.date = DateGenerator { fixedDate }
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("Debug msg", level: .debug)
			try await handler.log("Info msg", level: .info)
			try await handler.log("Warning msg", level: .warning)
			try await handler.log("Error msg", level: .error)
		}

		let logFile = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let content = try String(contentsOf: logFile, encoding: .utf8)

		#expect(content.contains("debug: Debug msg"))
		#expect(content.contains("info: Info msg"))
		#expect(content.contains("warning: Warning msg"))
		#expect(content.contains("error: Error msg"))
	}

	@Test func rotatesFileAtMidnight() async throws {
		let currentDate = LockIsolated(Date(timeIntervalSince1970: 1_700_000_000)) // 2023-11-14
		let nextDay = Date(timeIntervalSince1970: 1_700_000_000 + 86400) // 2023-11-15

		try await withDependencies {
			$0.date = DateGenerator { currentDate.value }
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("Day one message", level: .info)

			// Advance to next day
			currentDate.setValue(nextDay)
			try await handler.log("Day two message", level: .info)
		}

		let day1File = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let day2File = tempDirectory.appending(components: "2023-11-15", ".ISORecorder.log")

		#expect(FileManager.default.fileExists(atPath: day1File.path()))
		#expect(FileManager.default.fileExists(atPath: day2File.path()))

		let day1Content = try String(contentsOf: day1File, encoding: .utf8)
		let day2Content = try String(contentsOf: day2File, encoding: .utf8)

		#expect(day1Content.contains("Day one message"))
		#expect(day2Content.contains("Day two message"))
		#expect(!day1Content.contains("Day two message"))
		#expect(!day2Content.contains("Day one message"))
	}

	@Test func reusesFileHandleWithinSameDay() async throws {
		let currentDate = LockIsolated(Date(timeIntervalSince1970: 1_700_000_000)) // 2023-11-14

		try await withDependencies {
			$0.date = DateGenerator {
				// Advance time slightly within the same day
				currentDate.withValue {
					$0 = $0.addingTimeInterval(1)
					return $0
				}
			}
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("Message 1", level: .info)
			try await handler.log("Message 2", level: .info)
			try await handler.log("Message 3", level: .info)
		}

		// All messages should be in the same file
		let logFile = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let content = try String(contentsOf: logFile, encoding: .utf8)
		let lines = content.components(separatedBy: "\n").filter { !$0.isEmpty }

		#expect(lines.count == 3)
	}

	@Test func createsRecordingDayDirectoryIfNeeded() async throws {
		let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
		let recordingDayDirectory = tempDirectory.appending(component: "2023-11-14")

		// Verify the recording day directory doesn't exist yet
		#expect(!FileManager.default.fileExists(atPath: recordingDayDirectory.path()))

		try await withDependencies {
			$0.date = DateGenerator { fixedDate }
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("Test message", level: .info)
		}

		#expect(FileManager.default.fileExists(atPath: recordingDayDirectory.path()))
	}

	@Test func handlesSpecialCharactersInMessage() async throws {
		let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

		try await withDependencies {
			$0.date = DateGenerator { fixedDate }
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("Message with émojis 🎉 and spëcial çharacters", level: .info)
		}

		let logFile = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let content = try String(contentsOf: logFile, encoding: .utf8)

		#expect(content.contains("émojis 🎉"))
		#expect(content.contains("spëcial çharacters"))
	}

	@Test func handlesNewlinesInMessage() async throws {
		let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

		try await withDependencies {
			$0.date = DateGenerator { fixedDate }
			$0.calendar = Calendar(identifier: .gregorian)
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("Line one\nLine two", level: .info)
			try await handler.log("Next entry", level: .info)
		}

		let logFile = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let content = try String(contentsOf: logFile, encoding: .utf8)

		#expect(content.contains("Line one\nLine two"))
		#expect(content.contains("Next entry"))
	}

	@Test func rotatesAtMidnightLocalTime() async throws {
		// 2023-11-15 04:00:00 UTC = 2023-11-14 23:00:00 EST (UTC-5)
		let beforeMidnightEST = Date(timeIntervalSince1970: 1_700_020_800)
		// 2023-11-15 05:00:01 UTC = 2023-11-15 00:00:01 EST
		let afterMidnightEST = Date(timeIntervalSince1970: 1_700_024_401)

		let currentDate = LockIsolated(beforeMidnightEST)

		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = TimeZone(identifier: "America/New_York")!

		try await withDependencies {
			$0.date = DateGenerator { currentDate.value }
			$0.calendar = calendar
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			// Log before midnight EST - should use Nov 14 filename
			try await handler.log("Before midnight EST", level: .info)

			// Advance past midnight EST
			currentDate.setValue(afterMidnightEST)
			try await handler.log("After midnight EST", level: .info)
		}

		// Files should be named according to EST dates, not UTC
		let nov14File = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let nov15File = tempDirectory.appending(components: "2023-11-15", ".ISORecorder.log")

		#expect(FileManager.default.fileExists(atPath: nov14File.path()))
		#expect(FileManager.default.fileExists(atPath: nov15File.path()))

		let nov14Content = try String(contentsOf: nov14File, encoding: .utf8)
		let nov15Content = try String(contentsOf: nov15File, encoding: .utf8)

		#expect(nov14Content.contains("Before midnight EST"))
		#expect(nov15Content.contains("After midnight EST"))
	}

	@Test func usesLocalTimeZoneForFilename() async throws {
		// 2023-11-15 04:00:00 UTC = 2023-11-14 23:00:00 EST (UTC-5)
		// In UTC this is Nov 15, but in EST it's still Nov 14
		let fixedDate = Date(timeIntervalSince1970: 1_700_020_800)

		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = TimeZone(identifier: "America/New_York")!

		try await withDependencies {
			$0.date = DateGenerator { fixedDate }
			$0.calendar = calendar
		} operation: {
			let handler = FileLogHandler(recordingDirectory: { tempDirectory })

			try await handler.log("Test message", level: .info)
		}

		// File should be named for Nov 14 (EST), not Nov 15 (UTC)
		let nov14File = tempDirectory.appending(components: "2023-11-14", ".ISORecorder.log")
		let nov15File = tempDirectory.appending(components: "2023-11-15", ".ISORecorder.log")

		#expect(FileManager.default.fileExists(atPath: nov14File.path()))
		#expect(!FileManager.default.fileExists(atPath: nov15File.path()))
	}
}
