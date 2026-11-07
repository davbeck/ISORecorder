import Foundation

struct DiskSpace: Equatable {
	enum Error: Swift.Error, Equatable {
		case destinationUnavailable(URL)
	}

	var totalCapacity: Int64?
	var availableCapacity: Int64?

	static func lowSpaceThreshold(forTotalCapacity totalCapacity: Int64?) -> Int64 {
		guard let totalCapacity, totalCapacity > 0 else { return 50 * 1000 * 1000 * 1000 }
		return min(50 * 1000 * 1000 * 1000, totalCapacity / 10)
	}

	static func space(for url: URL, fileManager: FileManager = .default) throws -> Self {
		try ensureDestinationDirectoryAvailable(at: url, fileManager: fileManager)

		// The usage-specific capacity values can include APFS purgeable space. An
		// AVAssetWriter already in progress fails when it reaches that space, even
		// if APFS reclaims it during the failed write, so only report capacity that
		// is immediately writable.
		var uncachedURL = url
		uncachedURL.removeAllCachedResourceValues()
		let resourceValues = try? uncachedURL.resourceValues(forKeys: [
			.volumeAvailableCapacityKey,
			.volumeTotalCapacityKey,
		])

		var diskSpace = Self(
			totalCapacity: bestCapacity([
				resourceValues?.volumeTotalCapacity.map(Int64.init),
			]),
			availableCapacity: bestCapacity([
				resourceValues?.volumeAvailableCapacity.map(Int64.init),
			]),
		)

		if diskSpace.totalCapacity ?? 0 <= 0 || diskSpace.availableCapacity ?? 0 <= 0 {
			let attributes = try fileManager.attributesOfFileSystem(forPath: url.path())

			if diskSpace.totalCapacity ?? 0 <= 0 {
				diskSpace.totalCapacity = (attributes[.systemSize] as? NSNumber)?.int64Value
			}

			if diskSpace.availableCapacity ?? 0 <= 0 {
				diskSpace.availableCapacity = (attributes[.systemFreeSize] as? NSNumber)?.int64Value
			}
		}

		return diskSpace
	}

	private static func bestCapacity(_ capacities: [Int64?]) -> Int64? {
		let capacities = capacities.compactMap(\.self)
		return capacities.first { $0 > 0 } ?? capacities.first
	}

	private static func ensureDestinationDirectoryAvailable(at url: URL, fileManager: FileManager) throws {
		var isDirectory: ObjCBool = false
		if fileManager.fileExists(atPath: url.path(), isDirectory: &isDirectory) {
			guard isDirectory.boolValue else { throw Error.destinationUnavailable(url) }
			return
		}

		do {
			try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
		} catch {
			throw Error.destinationUnavailable(url)
		}
	}
}
