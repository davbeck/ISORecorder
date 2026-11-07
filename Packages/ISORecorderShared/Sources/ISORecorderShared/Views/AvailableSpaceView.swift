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

#Preview {
	AvailableSpaceView(recordingDirectory: .moviesDirectory)
		.padding()
}
