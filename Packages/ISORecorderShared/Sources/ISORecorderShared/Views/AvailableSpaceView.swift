import Dependencies
import Foundation
import SFSafeSymbols
import SwiftUI

public struct AvailableSpaceView: View {
	@Dependency(\.continuousClock) private var clock

	var recordingDirectory: URL

	@State private var systemSize: Int64?
	@State private var availableSpace: Int64?
	@State private var diskError: Error?

	public init(recordingDirectory: URL) {
		self.recordingDirectory = recordingDirectory
	}

	public var body: some View {
		Group {
			switch presentation {
			case let .normal(message):
				Text(message)
					.foregroundStyle(.secondary)
			case let .warning(message):
				HStack(spacing: 6) {
					Image(systemName: "exclamationmark.triangle.fill")
						.foregroundStyle(Color(nsColor: .systemYellow))
						.accessibilityHidden(true)

					Text(message)
				}
			case let .error(message):
				HStack(spacing: 6) {
					Image(systemName: "exclamationmark.octagon.fill")
						.foregroundStyle(Color(nsColor: .systemRed))
						.accessibilityHidden(true)

					Text(message)
				}
			case .loading:
				Text("Checking available space…")
					.foregroundStyle(.secondary)
			}
		}
		.task(id: recordingDirectory) {
			await getAvailableSpace()

			for await _ in clock.timer(interval: .seconds(60)) {
				await getAvailableSpace()
			}
		}
	}

	private var presentation: Presentation {
		if let diskError {
			if case DiskSpace.Error.destinationUnavailable = diskError {
				return .error("Recording folder unavailable")
			}
			return .warning("Available space couldn’t be checked")
		}

		guard let availableSpace else { return .loading }

		let message = if let systemSize {
			"\(availableSpace.formatted(.byteCount(style: .file))) of \(systemSize.formatted(.byteCount(style: .file))) available"
		} else {
			"\(availableSpace.formatted(.byteCount(style: .file))) available"
		}

		// Low space can degrade or shorten a recording, but the source is still recording.
		let lowSpaceThreshold = DiskSpace.lowSpaceThreshold(forTotalCapacity: systemSize)
		let criticalSpaceThreshold = min(1 * 1000 * 1000 * 1000, lowSpaceThreshold / 5)
		if availableSpace < criticalSpaceThreshold {
			return .error("Storage is critically low — \(message)")
		}
		if availableSpace < lowSpaceThreshold {
			return .warning("Storage is running low — \(message)")
		}
		return .normal(message)
	}

	private enum Presentation {
		case loading
		case normal(String)
		case warning(String)
		case error(String)
	}

	func getAvailableSpace() async {
		do {
			let diskSpace = try DiskSpace.space(for: recordingDirectory)

			self.systemSize = diskSpace.totalCapacity
			self.availableSpace = diskSpace.availableCapacity
			self.diskError = nil
		} catch {
			self.systemSize = nil
			self.availableSpace = nil
			self.diskError = error
			log.error("Failed to get available disk space", error)
		}
	}
}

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

#Preview {
	AvailableSpaceView(recordingDirectory: .moviesDirectory)
		.padding()
}
