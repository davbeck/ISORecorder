import CustomDump
import Foundation
import Testing
@testable import ISORecorderShared

@Suite("RecordingVolumeController")
struct RecordingVolumeControllerTests {
	@Test func infersExternalVolumeIdentityFromSavedPath() {
		let identity = RecordingVolumeIdentity.inferred(
			from: URL(filePath: "/Volumes/Recordings/ISO/Sunday"),
		)

		expectNoDifference(
			identity,
			RecordingVolumeIdentity(
				relativePath: "ISO/Sunday",
				name: "Recordings",
				uuid: nil,
			),
		)
	}

	@Test func doesNotInferVolumeIdentityForLocalPath() {
		expectNoDifference(
			RecordingVolumeIdentity.inferred(from: URL(filePath: "/Users/test/Movies/Recordings")),
			nil,
		)
	}

	@Test func rebuildsDestinationAtActualMountPoint() {
		let identity = RecordingVolumeIdentity(
			relativePath: "ISO/Sunday",
			name: "Recordings",
			uuid: UUID(uuidString: "E3D913B8-C793-41DC-AD85-50C6EEDC2B84"),
		)

		expectNoDifference(
			identity.destinationURL(mountedAt: URL(filePath: "/Volumes/Recordings 1")),
			URL(filePath: "/Volumes/Recordings 1/ISO/Sunday", directoryHint: .isDirectory),
		)
	}

	@Test func rebuildsVolumeRootDestination() {
		let identity = RecordingVolumeIdentity(
			relativePath: "",
			name: "Recordings",
			uuid: nil,
		)

		expectNoDifference(
			identity.destinationURL(mountedAt: URL(filePath: "/Volumes/Recordings")),
			URL(filePath: "/Volumes/Recordings"),
		)
	}
}
