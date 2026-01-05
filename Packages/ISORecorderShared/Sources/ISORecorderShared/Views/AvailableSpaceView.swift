import Dependencies
import Foundation
import SFSafeSymbols
import SwiftUI

public struct AvailableSpaceView: View {
	@Dependency(\.continuousClock) private var clock

	var recordingDirectory: URL

	@State private var systemSize: Int?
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
			async let resourceValues = recordingDirectory.resourceValues(forKeys: [URLResourceKey.volumeAvailableCapacityForImportantUsageKey, URLResourceKey.volumeTotalCapacityKey])

			self.systemSize = try await resourceValues.volumeTotalCapacity
			self.availableSpace = try await resourceValues.volumeAvailableCapacityForImportantUsage
		} catch {
			log.error("Failed to get available disk space", error)
		}
	}
}

#Preview {
	AvailableSpaceView(recordingDirectory: .moviesDirectory)
		.padding()
}
