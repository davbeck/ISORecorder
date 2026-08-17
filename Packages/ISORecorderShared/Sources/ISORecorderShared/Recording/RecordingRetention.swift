import Dependencies
import Foundation

struct RecordingRetention: Sendable {
	var deleteOldRecordingsIfNeeded: @Sendable (URL, Date, Calendar) async throws -> [URL]
}

extension RecordingRetention: DependencyKey {
	static var liveValue: Self {
		Self { recordingDirectory, now, calendar in
			try await Task.detached(priority: .utility) {
				try deleteOldRecordingsIfNeeded(
					in: recordingDirectory,
					now: now,
					calendar: calendar,
				)
			}.value
		}
	}

	static var testValue: Self {
		Self(deleteOldRecordingsIfNeeded: { _, _, _ in [] })
	}

	static func deleteOldRecordingsIfNeeded(
		in recordingDirectory: URL,
		now: Date,
		calendar: Calendar,
		fileManager: FileManager = .default,
		diskSpace: ((URL) throws -> DiskSpace)? = nil,
	) throws -> [URL] {
		let diskSpace = diskSpace ?? { try DiskSpace.space(for: $0, fileManager: fileManager) }
		let initialSpace = try diskSpace(recordingDirectory)
		guard
			let totalCapacity = initialSpace.totalCapacity,
			let availableCapacity = initialSpace.availableCapacity
		else { return [] }
		let lowSpaceThreshold = DiskSpace.lowSpaceThreshold(forTotalCapacity: totalCapacity)
		guard availableCapacity < lowSpaceThreshold else { return [] }

		let startOfToday = calendar.startOfDay(for: now)
		let dateStyle = Date.ISO8601FormatStyle(timeZone: calendar.timeZone)
			.year().month().day()
		let candidates = try fileManager.contentsOfDirectory(
			at: recordingDirectory,
			includingPropertiesForKeys: [.isDirectoryKey],
			options: [.skipsHiddenFiles],
		)
		.compactMap { url -> (url: URL, date: Date)? in
			guard
				(try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
				let date = try? dateStyle.parse(url.lastPathComponent),
				dateStyle.format(date) == url.lastPathComponent,
				date < startOfToday
			else { return nil }
			return (url, date)
		}
		.sorted { $0.date < $1.date }

		var deletedDirectories: [URL] = []
		for candidate in candidates {
			let contents = try fileManager.contentsOfDirectory(
				at: candidate.url,
				includingPropertiesForKeys: nil,
			)
			guard !contents.contains(where: { $0.pathExtension == "partial" }) else { continue }

			try fileManager.removeItem(at: candidate.url)
			deletedDirectories.append(candidate.url)

			let currentSpace = try diskSpace(recordingDirectory)
			guard let availableCapacity = currentSpace.availableCapacity else { break }
			if availableCapacity >= lowSpaceThreshold {
				break
			}
		}

		return deletedDirectories
	}
}

extension DependencyValues {
	var recordingRetention: RecordingRetention {
		get { self[RecordingRetention.self] }
		set { self[RecordingRetention.self] = newValue }
	}
}
