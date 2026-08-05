import AVFoundation
import NDI
import SFSafeSymbols
import Sharing
import SwiftUI

struct SourceRow: View {
	let source: Source
	let isConnected: Bool

	var body: some View {
		HStack(spacing: 8) {
			sourceIcon
				.foregroundStyle(isConnected ? .primary : .secondary)
				.frame(width: 16)

			VStack(alignment: .leading, spacing: 2) {
				Text(source.name)
					.lineLimit(1)
				if !isConnected {
					Text("Disconnected")
						.font(.caption)
						.foregroundStyle(.secondary)
				} else {
					Text(sourceTypeLabel)
						.font(.caption)
						.foregroundStyle(.secondary)
				}
			}
		}
		.padding(.vertical, 2)
	}

	@ViewBuilder
	private var sourceIcon: some View {
		switch source.connectionType {
		case .ndi:
			Image(systemSymbol: .network)
		case .videoDevice:
			Image(systemSymbol: .video)
		case .audioDevice:
			Image(systemSymbol: .microphone)
		}
	}

	private var sourceTypeLabel: String {
		switch source.connectionType {
		case .ndi:
			return "NDI"
		case let .videoDevice(_, audioID):
			return audioID == nil ? "Camera" : "Camera + Audio"
		case .audioDevice:
			return "Audio"
		}
	}
}
