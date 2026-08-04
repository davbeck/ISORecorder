import Dependencies
import Foundation

struct RecordingDestinationAvailability: Sendable {
	var ensureAvailable: @Sendable (URL) -> Bool
}

extension RecordingDestinationAvailability: DependencyKey {
	static var liveValue: Self {
		live()
	}

	static var testValue: Self {
		Self(ensureAvailable: { _ in true })
	}

	static func live(
		volumesDirectory: URL = URL(filePath: "/Volumes", directoryHint: .isDirectory),
		mountedVolumeURLs: (@Sendable () -> [URL])? = nil,
	) -> Self {
		let mountedVolumeURLs: @Sendable () -> [URL] = mountedVolumeURLs ?? {
			FileManager.default.mountedVolumeURLs(
				includingResourceValuesForKeys: nil,
				options: [],
			) ?? []
		}

		return Self { url in
			let fileManager = FileManager.default
			let url = url.standardizedFileURL
			guard url.isFileURL else { return false }

			if let requiredVolume = requiredMountedVolume(
				for: url,
				volumesDirectory: volumesDirectory,
			) {
				let mountedVolumePaths = Set(mountedVolumeURLs().map { $0.standardizedFileURL.path() })
				guard mountedVolumePaths.contains(requiredVolume.path()) else { return false }
			}

			if isWritableDirectory(at: url, fileManager: fileManager) {
				return true
			}

			var isDirectory: ObjCBool = false
			guard !fileManager.fileExists(atPath: url.path(), isDirectory: &isDirectory) else { return false }
			guard hasWritableExistingAncestor(of: url, fileManager: fileManager) else { return false }

			do {
				try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
				return isWritableDirectory(at: url, fileManager: fileManager)
			} catch {
				return false
			}
		}
	}

	private static func requiredMountedVolume(for url: URL, volumesDirectory: URL) -> URL? {
		let urlComponents = url.standardizedFileURL.pathComponents
		let volumesDirectory = volumesDirectory.standardizedFileURL
		let volumeComponents = volumesDirectory.pathComponents

		guard urlComponents.count > volumeComponents.count,
		      urlComponents.starts(with: volumeComponents)
		else { return nil }

		return volumesDirectory
			.appending(component: urlComponents[volumeComponents.count], directoryHint: .isDirectory)
			.standardizedFileURL
	}

	private static func hasWritableExistingAncestor(of url: URL, fileManager: FileManager) -> Bool {
		var candidate = url.deletingLastPathComponent()

		while true {
			var isDirectory: ObjCBool = false
			if fileManager.fileExists(atPath: candidate.path(), isDirectory: &isDirectory) {
				return isDirectory.boolValue && fileManager.isWritableFile(atPath: candidate.path())
			}

			let parent = candidate.deletingLastPathComponent()
			guard parent != candidate else { return false }
			candidate = parent
		}
	}

	private static func isWritableDirectory(at url: URL, fileManager: FileManager) -> Bool {
		var isDirectory: ObjCBool = false
		return fileManager.fileExists(atPath: url.path(), isDirectory: &isDirectory)
			&& isDirectory.boolValue
			&& fileManager.isWritableFile(atPath: url.path())
	}
}

extension DependencyValues {
	var recordingDestinationAvailability: RecordingDestinationAvailability {
		get { self[RecordingDestinationAvailability.self] }
		set { self[RecordingDestinationAvailability.self] = newValue }
	}
}
