import AVFoundation
import NDI
import Sharing
import SwiftUI

struct SourceList: View {
	@Shared(.configuration) private var configuration

	@State private var finder = NDIFindManager.shared
	@State private var videoDiscoverySession = AVCaptureDevice.DiscoverySession(
		deviceTypes: [
			.builtInWideAngleCamera,

			.continuityCamera,
			.deskViewCamera,
			.external,
		],
		mediaType: .video,
		position: .unspecified
	)
	@State private var audioDiscoverySession = AVCaptureDevice.DiscoverySession(
		deviceTypes: [.microphone],
		mediaType: .audio,
		position: .unspecified
	)

	var sources: [NDISource] {
		finder?.sources ?? []
	}

	var disconnectedSources: [String] {
		configuration.ndiSourceNames.sorted()
			.filter { input in
				!sources.contains(where: { $0.name == input })
			}
	}

	var body: some View {
		List {
			Section("Cameras") {
				ForEach(videoDiscoverySession.devices, id: \.uniqueID) { device in
					Toggle(device.localizedName, isOn: Binding($configuration).videoDeviceIDs[contains: device.uniqueID])
				}
			}
			Section("Audio Inputs") {
				ForEach(audioDiscoverySession.devices, id: \.uniqueID) { device in
					Toggle(device.localizedName, isOn: Binding($configuration).audioDeviceIDs[contains: device.uniqueID])
				}
			}

			Section("NDI Sources") {
				ForEach(disconnectedSources, id: \.self) { input in
					Toggle("\(input) (Disconnected)", isOn: Binding($configuration).ndiSourceNames[contains: input])
				}

				ForEach(sources) { source in
					Toggle(source.name, isOn: Binding($configuration).ndiSourceNames[contains: source.name])
				}
			}
		}
		.listStyle(.bordered)
		.padding()
	}
}

#Preview {
	SourceList()
}
