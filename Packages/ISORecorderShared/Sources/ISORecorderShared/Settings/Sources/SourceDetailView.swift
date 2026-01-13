import AVFoundation
import NDI
import SFSafeSymbols
import Sharing
import SwiftUI

final class SourceDetailCoordinator {
	@Shared(.configuration) private var configuration

	let id: Source.ID

	init(id: Source.ID) {
		self.id = id
	}
	
	var defaultName: String {
		configuration.sources[id: id]?.defaultName ?? ""
	}

	var customName: String {
		get {
			configuration.sources[id: id]?.customName ?? ""
		}
		set {
			$configuration.withLock {
				$0.sources[id: id]?.customName = newValue
			}
		}
	}
}

struct SourceDetailView: View {
	var id: Source.ID
	
	var body: some View {
		_SourceDetailView(id: id)
			.id(id)
	}
}

struct _SourceDetailView: View {
	@State private var coordinator: SourceDetailCoordinator

	init(id: Source.ID) {
		_coordinator = .init(initialValue: .init(id: id))
	}

	var body: some View {
		ScrollView {
			Form {
				TextField("Name", text: $coordinator.customName, prompt: Text(coordinator.defaultName))

//				Section {
//					HStack {
//						Text("Status")
//						Spacer()
//						HStack(spacing: 6) {
//							Circle()
//								.fill(isConnected ? .green : .red)
//								.frame(width: 8, height: 8)
//							Text(isConnected ? "Connected" : "Disconnected")
//								.foregroundStyle(.secondary)
//						}
//					}
//
//					HStack {
//						Text("Type")
//						Spacer()
//						Text(sourceTypeLabel)
//							.foregroundStyle(.secondary)
//					}
//
//					HStack {
//						Text("Device Name")
//						Spacer()
//						Text(source.defaultName)
//							.foregroundStyle(.secondary)
//							.lineLimit(1)
//					}
//				}
			}
		}
		.scrollClipDisabled()
	}

//	private var sourceTypeLabel: String {
//		switch source.connectionType {
//		case .ndi:
//			return "NDI Source"
//		case .videoDevice:
//			return "Video Device"
//		case .audioDevice:
//			return "Audio Device"
//		}
//	}
}
