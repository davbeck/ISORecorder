import Dependencies
@preconcurrency import DiskArbitration
import Foundation
import IOKit

struct RecordingVolumeIdentity: Codable, Equatable, Sendable {
	var relativePath: String
	var name: String
	var uuid: UUID?

	func destinationURL(mountedAt volumeURL: URL) -> URL {
		guard !relativePath.isEmpty else { return volumeURL.standardizedFileURL }
		return volumeURL
			.appending(path: relativePath, directoryHint: .isDirectory)
			.standardizedFileURL
	}

	static func inferred(from url: URL) -> Self? {
		let urlComponents = url.standardizedFileURL.pathComponents
		let volumesComponents = URL(filePath: "/Volumes", directoryHint: .isDirectory).pathComponents
		guard
			urlComponents.count > volumesComponents.count,
			urlComponents.starts(with: volumesComponents)
		else { return nil }

		return Self(
			relativePath: urlComponents.dropFirst(volumesComponents.count + 1).joined(separator: "/"),
			name: urlComponents[volumesComponents.count],
			uuid: nil,
		)
	}
}

struct RecordingVolumeInformation: Equatable, Sendable {
	var identity: RecordingVolumeIdentity
	var mountedVolumeURL: URL
	var isExternal: Bool
}

struct RecordingVolumeController: Sendable {
	var information: @Sendable (URL) -> RecordingVolumeInformation?
	var mount: @Sendable (RecordingVolumeIdentity) async throws -> URL?
	var unmount: @Sendable (URL) async throws -> Void
}

extension RecordingVolumeController: DependencyKey {
	static var liveValue: Self {
		let diskArbitration = DiskArbitrationRecordingVolumeController()
		return Self(
			information: { url in
				guard
					let values = try? url.resourceValues(forKeys: [
						.volumeIsInternalKey,
						.volumeNameKey,
						.volumeURLKey,
						.volumeUUIDStringKey,
					]),
					let volumeURL = values.volume,
					let volumeName = values.volumeName
				else { return nil }

				let urlComponents = url.standardizedFileURL.pathComponents
				let volumeComponents = volumeURL.standardizedFileURL.pathComponents
				guard urlComponents.starts(with: volumeComponents) else { return nil }

				return RecordingVolumeInformation(
					identity: RecordingVolumeIdentity(
						relativePath: urlComponents.dropFirst(volumeComponents.count).joined(separator: "/"),
						name: volumeName,
						uuid: values.volumeUUIDString.flatMap(UUID.init(uuidString:)),
					),
					mountedVolumeURL: volumeURL.standardizedFileURL,
					isExternal: values.volumeIsInternal == false,
				)
			},
			mount: { identity in
				guard let diskArbitration else {
					throw RecordingVolumeControllerError("Disk Arbitration is unavailable.")
				}
				return try await diskArbitration.mount(identity)
			},
			unmount: { volumeURL in
				guard let diskArbitration else {
					throw RecordingVolumeControllerError("Disk Arbitration is unavailable.")
				}
				try await diskArbitration.unmount(volumeURL)
			},
		)
	}

	static var testValue: Self {
		Self(
			information: { _ in nil },
			mount: { _ in nil },
			unmount: { _ in },
		)
	}
}

extension DependencyValues {
	var recordingVolumeController: RecordingVolumeController {
		get { self[RecordingVolumeController.self] }
		set { self[RecordingVolumeController.self] = newValue }
	}
}

extension Configuration {
	var recordingVolumeIdentity: RecordingVolumeIdentity? {
		guard let recordingVolumeRelativePath, let recordingVolumeName else { return nil }
		return RecordingVolumeIdentity(
			relativePath: recordingVolumeRelativePath,
			name: recordingVolumeName,
			uuid: recordingVolumeUUID,
		)
	}
}

extension URL {
	var isMountedBelowVolumesDirectory: Bool {
		RecordingVolumeIdentity.inferred(from: self) != nil
	}
}

private final class DiskArbitrationRecordingVolumeController: @unchecked Sendable {
	private let queue = DispatchQueue(
		label: "co.davidbeck.ISORecorder.disk-arbitration",
		qos: .userInitiated,
	)
	private let session: DASession

	init?() {
		guard let session = DASessionCreate(kCFAllocatorDefault) else { return nil }
		self.session = session
		DASessionSetDispatchQueue(session, queue)
	}

	deinit {
		DASessionSetDispatchQueue(session, nil)
	}

	func mount(_ identity: RecordingVolumeIdentity) async throws -> URL? {
		let candidates = await candidates()
		let uuidCandidate = identity.uuid.flatMap { uuid in
			candidates.first { $0.uuid == uuid }
		}
		let nameCandidates = candidates.filter { $0.name == identity.name && $0.uuid != identity.uuid }

		for candidate in [uuidCandidate].compactMap(\.self) + nameCandidates {
			if let mountedVolumeURL = candidate.mountedVolumeURL {
				return mountedVolumeURL
			}

			do {
				return try await mount(candidate.disk)
			} catch {
				log.error("Failed to mount recording volume \(candidate.name)", error)
			}
		}

		return nil
	}

	func unmount(_ volumeURL: URL) async throws {
		guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volumeURL as CFURL) else {
			throw RecordingVolumeControllerError("The recording volume is no longer mounted.")
		}

		try await withCheckedThrowingContinuation { continuation in
			let context = Unmanaged.passRetained(DiskUnmountContext(continuation)).toOpaque()
			DADiskUnmount(
				disk,
				DADiskUnmountOptions(kDADiskUnmountOptionDefault),
				diskUnmountCallback,
				context,
			)
		}
	}

	private func candidates() async -> [DiskCandidate] {
		await withCheckedContinuation { continuation in
			queue.async { [self] in
				continuation.resume(returning: currentCandidates())
			}
		}
	}

	private func currentCandidates() -> [DiskCandidate] {
		var iterator: io_iterator_t = 0
		guard
			let matching = IOServiceMatching("IOMedia"),
			IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
		else { return [] }
		defer { IOObjectRelease(iterator) }

		var candidates: [DiskCandidate] = []
		while true {
			let media = IOIteratorNext(iterator)
			guard media != 0 else { break }
			defer { IOObjectRelease(media) }

			guard
				let disk = DADiskCreateFromIOMedia(kCFAllocatorDefault, session, media),
				let description = DADiskCopyDescription(disk) as? [CFString: Any],
				description[kDADiskDescriptionVolumeMountableKey] as? Bool == true,
				let name = description[kDADiskDescriptionVolumeNameKey] as? String
			else { continue }

			candidates.append(DiskCandidate(
				disk: disk,
				name: name,
				uuid: volumeUUID(description[kDADiskDescriptionVolumeUUIDKey]),
				mountedVolumeURL: description[kDADiskDescriptionVolumePathKey] as? URL,
			))
		}

		return candidates.sorted { $0.bsdName < $1.bsdName }
	}

	private func mount(_ disk: DADisk) async throws -> URL {
		try await withCheckedThrowingContinuation { continuation in
			let context = Unmanaged.passRetained(DiskMountContext(continuation)).toOpaque()
			DADiskMount(
				disk,
				nil,
				DADiskMountOptions(kDADiskMountOptionDefault),
				diskMountCallback,
				context,
			)
		}
	}

	private func volumeUUID(_ value: Any?) -> UUID? {
		guard
			let value,
			CFGetTypeID(value as CFTypeRef) == CFUUIDGetTypeID()
		else { return nil }

		let cfUUID = value as! CFUUID
		let uuidString = CFUUIDCreateString(kCFAllocatorDefault, cfUUID) as String
		return UUID(uuidString: uuidString)
	}
}

private final class DiskCandidate: @unchecked Sendable {
	let disk: DADisk
	let name: String
	let uuid: UUID?
	let mountedVolumeURL: URL?
	let bsdName: String

	init(disk: DADisk, name: String, uuid: UUID?, mountedVolumeURL: URL?) {
		self.disk = disk
		self.name = name
		self.uuid = uuid
		self.mountedVolumeURL = mountedVolumeURL?.standardizedFileURL
		self.bsdName = DADiskGetBSDName(disk).map(String.init(cString:)) ?? ""
	}
}

private struct RecordingVolumeControllerError: LocalizedError {
	let errorDescription: String?

	init(_ errorDescription: String) {
		self.errorDescription = errorDescription
	}
}

private final class DiskMountContext: @unchecked Sendable {
	let continuation: CheckedContinuation<URL, any Error>

	init(_ continuation: CheckedContinuation<URL, any Error>) {
		self.continuation = continuation
	}
}

private final class DiskUnmountContext: @unchecked Sendable {
	let continuation: CheckedContinuation<Void, any Error>

	init(_ continuation: CheckedContinuation<Void, any Error>) {
		self.continuation = continuation
	}
}

private func diskMountCallback(
	_ disk: DADisk,
	_ dissenter: DADissenter?,
	_ context: UnsafeMutableRawPointer?,
) {
	guard let contextPointer = context else { return }
	let context = Unmanaged<DiskMountContext>.fromOpaque(contextPointer).takeRetainedValue()
	if let dissenter {
		context.continuation.resume(throwing: RecordingVolumeControllerError(dissenter.message))
	} else if
		let description = DADiskCopyDescription(disk) as? [CFString: Any],
		let volumeURL = description[kDADiskDescriptionVolumePathKey] as? URL
	{
		context.continuation.resume(returning: volumeURL.standardizedFileURL)
	} else {
		context.continuation.resume(throwing: RecordingVolumeControllerError("The recording volume mounted without a path."))
	}
}

private func diskUnmountCallback(
	_ disk: DADisk,
	_ dissenter: DADissenter?,
	_ context: UnsafeMutableRawPointer?,
) {
	_ = disk
	guard let contextPointer = context else { return }
	let context = Unmanaged<DiskUnmountContext>.fromOpaque(contextPointer).takeRetainedValue()
	if let dissenter {
		context.continuation.resume(throwing: RecordingVolumeControllerError(dissenter.message))
	} else {
		context.continuation.resume()
	}
}

private extension DADissenter {
	var message: String {
		(DADissenterGetStatusString(self) as String?)
			?? "Disk Arbitration failed with status \(DADissenterGetStatus(self))."
	}
}
