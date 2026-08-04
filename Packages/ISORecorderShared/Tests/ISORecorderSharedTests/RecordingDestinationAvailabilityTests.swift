import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import Testing
@testable import ISORecorderShared

@Suite("RecordingDestinationAvailability")
struct RecordingDestinationAvailabilityTests {
	@Dependency(\.uuid) var uuid

	@Test(.dependencies { $0.uuid = .incrementing })
	func createsMissingFolderOnMountedVolume() throws {
		let root = try makeTemporaryDirectory(named: "mounted")
		defer { try? FileManager.default.removeItem(at: root) }

		let volumesDirectory = root.appending(component: "Volumes", directoryHint: .isDirectory)
		let mountedVolume = volumesDirectory.appending(component: "Recorder", directoryHint: .isDirectory)
		let destination = mountedVolume.appending(components: "Recordings", "ISO")
		try FileManager.default.createDirectory(at: mountedVolume, withIntermediateDirectories: true)

		let availability = RecordingDestinationAvailability.live(
			volumesDirectory: volumesDirectory,
			mountedVolumeURLs: { [mountedVolume] in [mountedVolume] },
		)

		expectNoDifference(availability.ensureAvailable(destination), true)
		expectNoDifference(FileManager.default.fileExists(atPath: destination.path()), true)
	}

	@Test(.dependencies { $0.uuid = .incrementing })
	func doesNotCreateFolderWhenVolumeIsNotMounted() throws {
		let root = try makeTemporaryDirectory(named: "unmounted")
		defer { try? FileManager.default.removeItem(at: root) }

		let volumesDirectory = root.appending(component: "Volumes", directoryHint: .isDirectory)
		let mountPoint = volumesDirectory.appending(component: "Recorder", directoryHint: .isDirectory)
		let destination = mountPoint.appending(component: "Recordings", directoryHint: .isDirectory)
		try FileManager.default.createDirectory(at: volumesDirectory, withIntermediateDirectories: true)

		let availability = RecordingDestinationAvailability.live(
			volumesDirectory: volumesDirectory,
			mountedVolumeURLs: { [] },
		)

		expectNoDifference(availability.ensureAvailable(destination), false)
		expectNoDifference(FileManager.default.fileExists(atPath: mountPoint.path()), false)
	}

	@Test(.dependencies { $0.uuid = .incrementing })
	func rejectsStaleFolderWhenVolumeIsNotMounted() throws {
		let root = try makeTemporaryDirectory(named: "stale")
		defer { try? FileManager.default.removeItem(at: root) }

		let volumesDirectory = root.appending(component: "Volumes", directoryHint: .isDirectory)
		let destination = volumesDirectory.appending(components: "Recorder", "Recordings")
		try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

		let availability = RecordingDestinationAvailability.live(
			volumesDirectory: volumesDirectory,
			mountedVolumeURLs: { [] },
		)

		expectNoDifference(availability.ensureAvailable(destination), false)
	}

	@Test(.dependencies { $0.uuid = .incrementing })
	func createsMissingFolderAtLocalDestination() throws {
		let root = try makeTemporaryDirectory(named: "local")
		defer { try? FileManager.default.removeItem(at: root) }

		let destination = root.appending(components: "Recordings", "ISO")
		let availability = RecordingDestinationAvailability.live(
			volumesDirectory: root.appending(component: "Volumes", directoryHint: .isDirectory),
			mountedVolumeURLs: { [] },
		)

		expectNoDifference(availability.ensureAvailable(destination), true)
		expectNoDifference(FileManager.default.fileExists(atPath: destination.path()), true)
	}

	private func makeTemporaryDirectory(named name: String) throws -> URL {
		let directory = URL.temporaryDirectory
			.appending(components: "ISORecorderTests", name, uuid().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		return directory
	}
}
