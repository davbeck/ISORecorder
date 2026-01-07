import os
import Sharing
import SwiftUI
import UniformTypeIdentifiers

struct FeaturesSettingsView: View {
	@Shared(.useShortKeyframeInterval) private var useShortKeyframeInterval
	@Shared(.remoteControlServer) private var remoteControlServer

	var body: some View {
		List {
			Toggle("Use short keyframe interval", isOn: Binding($useShortKeyframeInterval))

			Toggle("Enable remote control", isOn: Binding($remoteControlServer))
		}
		.alternatingRowBackgrounds()
		.listStyle(.bordered)
		.padding()
	}
}

#Preview {
	FeaturesSettingsView()
}
