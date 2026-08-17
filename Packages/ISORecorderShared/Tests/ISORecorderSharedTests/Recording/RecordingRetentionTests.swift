import CustomDump
import Foundation
import Testing
@testable import ISORecorderShared

@Suite("RecordingRetention")
struct RecordingRetentionTests {
	@Test func deletesOldestDayUntilEnoughSpaceIsAvailable() throws {
		let recordingDirectory = try makeRecordingDirectory("deletes-oldest")
		defer { try? FileManager.default.removeItem(at: recordingDirectory) }
		let oldest = try makeDay("2026-08-12", in: recordingDirectory)
		let newer = try makeDay("2026-08-15", in: recordingDirectory)
		let today = try makeDay("2026-08-16", in: recordingDirectory)
		let future = try makeDay("2026-08-17", in: recordingDirectory)
		let unrelated = try makeDay("Exports", in: recordingDirectory)
		var spaceCheckCount = 0

		let deleted = try RecordingRetention.deleteOldRecordingsIfNeeded(
			in: recordingDirectory,
			now: date(2026, 8, 16),
			calendar: calendar,
			diskSpace: { _ in
				defer { spaceCheckCount += 1 }
				return spaceCheckCount == 0
					? DiskSpace(totalCapacity: 1000, availableCapacity: 50)
					: DiskSpace(totalCapacity: 1000, availableCapacity: 150)
			},
		)

		expectNoDifference(deleted.map(\.lastPathComponent), [oldest.lastPathComponent])
		expectNoDifference(FileManager.default.fileExists(atPath: oldest.path()), false)
		expectNoDifference(FileManager.default.fileExists(atPath: newer.path()), true)
		expectNoDifference(FileManager.default.fileExists(atPath: today.path()), true)
		expectNoDifference(FileManager.default.fileExists(atPath: future.path()), true)
		expectNoDifference(FileManager.default.fileExists(atPath: unrelated.path()), true)
	}

	@Test func neverDeletesTodaysRecordings() throws {
		let recordingDirectory = try makeRecordingDirectory("keeps-today")
		defer { try? FileManager.default.removeItem(at: recordingDirectory) }
		let yesterday = try makeDay("2026-08-15", in: recordingDirectory)
		let today = try makeDay("2026-08-16", in: recordingDirectory)

		let deleted = try RecordingRetention.deleteOldRecordingsIfNeeded(
			in: recordingDirectory,
			now: date(2026, 8, 16),
			calendar: calendar,
			diskSpace: { _ in DiskSpace(totalCapacity: 1000, availableCapacity: 0) },
		)

		expectNoDifference(deleted.map(\.lastPathComponent), [yesterday.lastPathComponent])
		expectNoDifference(FileManager.default.fileExists(atPath: today.path()), true)
	}

	@Test func skipsDaysWithInProgressRecordings() throws {
		let recordingDirectory = try makeRecordingDirectory("skips-in-progress")
		defer { try? FileManager.default.removeItem(at: recordingDirectory) }
		let inProgressDay = try makeDay("2026-08-14", in: recordingDirectory)
		let completedDay = try makeDay("2026-08-15", in: recordingDirectory)
		let partial = inProgressDay.appending(component: "Recording.mov.partial")
		expectNoDifference(FileManager.default.createFile(atPath: partial.path(), contents: Data()), true)

		let deleted = try RecordingRetention.deleteOldRecordingsIfNeeded(
			in: recordingDirectory,
			now: date(2026, 8, 16),
			calendar: calendar,
			diskSpace: { _ in DiskSpace(totalCapacity: 1000, availableCapacity: 0) },
		)

		expectNoDifference(deleted.map(\.lastPathComponent), [completedDay.lastPathComponent])
		expectNoDifference(FileManager.default.fileExists(atPath: inProgressDay.path()), true)
	}

	@Test func leavesRecordingsAloneWhenSpaceIsNotLow() throws {
		let recordingDirectory = try makeRecordingDirectory("not-low")
		defer { try? FileManager.default.removeItem(at: recordingDirectory) }
		let oldDay = try makeDay("2026-08-15", in: recordingDirectory)

		let deleted = try RecordingRetention.deleteOldRecordingsIfNeeded(
			in: recordingDirectory,
			now: date(2026, 8, 16),
			calendar: calendar,
			diskSpace: { _ in DiskSpace(totalCapacity: 1000, availableCapacity: 100) },
		)

		expectNoDifference(deleted, [])
		expectNoDifference(FileManager.default.fileExists(atPath: oldDay.path()), true)
	}

	@Test func leavesRecordingsAloneWhenCapacityIsUnavailable() throws {
		let recordingDirectory = try makeRecordingDirectory("capacity-unavailable")
		defer { try? FileManager.default.removeItem(at: recordingDirectory) }
		let oldDay = try makeDay("2026-08-15", in: recordingDirectory)

		let deleted = try RecordingRetention.deleteOldRecordingsIfNeeded(
			in: recordingDirectory,
			now: date(2026, 8, 16),
			calendar: calendar,
			diskSpace: { _ in DiskSpace(totalCapacity: 1000, availableCapacity: nil) },
		)

		expectNoDifference(deleted, [])
		expectNoDifference(FileManager.default.fileExists(atPath: oldDay.path()), true)
	}

	private var calendar: Calendar {
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = TimeZone(secondsFromGMT: 0)!
		return calendar
	}

	private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
		calendar.date(from: DateComponents(year: year, month: month, day: day))!
	}

	private func makeRecordingDirectory(_ name: String) throws -> URL {
		let directory = URL.temporaryDirectory
			.appending(components: "ISORecorderTests", "RecordingRetention", name)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		return directory
	}

	private func makeDay(_ name: String, in recordingDirectory: URL) throws -> URL {
		let directory = recordingDirectory.appending(component: name, directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
		return directory
	}
}
