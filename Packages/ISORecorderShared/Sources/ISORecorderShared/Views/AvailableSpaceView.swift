import Dependencies
import Foundation
import SFSafeSymbols
import SwiftUI

public struct AvailableSpaceView: View {
	@Dependency(\.continuousClock) private var clock

	var recordingDirectory: URL

	@State private var systemSize: Int64?
	@State private var availableSpace: Int64?

	public init(recordingDirectory: URL) {
		self.recordingDirectory = recordingDirectory
	}

	var hasLimitedSpace: Bool {
		guard let availableSpace else { return true }

		return availableSpace < 100 * 1000 * 1000 * 1000
	}

	public var body: some View {
		HStack {
			if hasLimitedSpace {
				Image(systemSymbol: .exclamationmarkCircleFill)
			}

			if let availableSpace {
				if let systemSize {
					Text("\(availableSpace.formatted(.byteCount(style: .file))) of \(systemSize.formatted(.byteCount(style: .file))) available")
				} else {
					Text("\(availableSpace.formatted(.byteCount(style: .file))) available")
				}
			} else {
				Text("Failed to get available disk space")
					.background(.red, in: .capsule)
			}
		}
		.padding(.vertical, hasLimitedSpace ? 2 : 0)
		.padding(.leading, hasLimitedSpace ? 2 : 0)
		.padding(.trailing, hasLimitedSpace ? 8 : 0)
		.foregroundStyle(hasLimitedSpace ? Color.white : Color.secondary)
		.background(hasLimitedSpace ? Color.red : Color.clear, in: .capsule)
		.bold()
		.task(id: recordingDirectory) {
			await getAvailableSpace()

			for await _ in clock.timer(interval: .seconds(60)) {
				await getAvailableSpace()
			}
		}
	}

	func getAvailableSpace() async {
		do {
			let diskSpace = try DiskSpace.space(for: recordingDirectory)

			self.systemSize = diskSpace.totalCapacity
			self.availableSpace = diskSpace.availableCapacity
		} catch {
			log.error("Failed to get available disk space", error)
		}
	}
}

struct DiskSpace: Equatable {
	var totalCapacity: Int64?
	var availableCapacity: Int64?

	static func space(for url: URL, fileManager: FileManager = .default) throws -> Self {
		let volumeURL = existingFilesystemURL(for: url, fileManager: fileManager)
		let resourceValues = try? volumeURL.resourceValues(forKeys: [
			.volumeAvailableCapacityForImportantUsageKey,
			.volumeAvailableCapacityForOpportunisticUsageKey,
			.volumeAvailableCapacityKey,
			.volumeTotalCapacityKey,
		])

		var diskSpace = Self(
			totalCapacity: bestCapacity([
				resourceValues?.volumeTotalCapacity.map(Int64.init),
			]),
			availableCapacity: bestCapacity([
				resourceValues?.volumeAvailableCapacityForImportantUsage,
				resourceValues?.volumeAvailableCapacityForOpportunisticUsage,
				resourceValues?.volumeAvailableCapacity.map(Int64.init),
			])
		)

		if diskSpace.totalCapacity ?? 0 <= 0 || diskSpace.availableCapacity ?? 0 <= 0 {
			let attributes = try fileManager.attributesOfFileSystem(forPath: volumeURL.path())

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

	private static func existingFilesystemURL(for url: URL, fileManager: FileManager) -> URL {
		var candidate = url.standardizedFileURL

		while !fileManager.fileExists(atPath: candidate.path()) {
			let parent = candidate.deletingLastPathComponent()
			guard parent.path() != candidate.path() else { break }
			candidate = parent
		}

		return candidate
	}
}

#Preview {
	AvailableSpaceView(recordingDirectory: .moviesDirectory)
		.padding()
}
