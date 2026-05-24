import Foundation
import Testing
@testable import ISORecorderShared

@Suite("DiskSpace")
struct DiskSpaceTests {
	@Test func returnsCapacitiesForExistingDirectory() throws {
		let diskSpace = try DiskSpace.space(for: .temporaryDirectory)

		#expect(diskSpace.totalCapacity != nil)
		#expect(diskSpace.availableCapacity != nil)
		#expect(diskSpace.totalCapacity ?? 0 > 0)
		#expect(diskSpace.availableCapacity ?? 0 > 0)
	}

	@Test func returnsCapacitiesForDirectoryThatDoesNotExistYet() throws {
		let directory = URL.temporaryDirectory
			.appending(component: UUID().uuidString)
			.appending(component: "Recordings")
		defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }

		let diskSpace = try DiskSpace.space(for: directory)

		#expect(FileManager.default.fileExists(atPath: directory.path()))
		#expect(diskSpace.totalCapacity != nil)
		#expect(diskSpace.availableCapacity != nil)
		#expect(diskSpace.totalCapacity ?? 0 > 0)
		#expect(diskSpace.availableCapacity ?? 0 > 0)
	}

	@Test func throwsDestinationUnavailableForUncreatableDirectory() throws {
		let directory = URL(filePath: "/dev/null")
			.appending(component: "Recordings")

		#expect(throws: DiskSpace.Error.destinationUnavailable(directory)) {
			try DiskSpace.space(for: directory)
		}
	}
}
