import os
import Sharing
import SwiftUI
import UniformTypeIdentifiers

struct FeaturesSettingsView: View {
	var body: some View {
		List {
			ForEach(FeatureFlag.allCases, id: \.self) { feature in
				FeatureToggle(feature: feature)
			}
		}
		.alternatingRowBackgrounds()
		.listStyle(.bordered)
		.padding()
	}
}

struct FeatureToggle: View {
	var feature: FeatureFlag

	@Feature private var isEnabled: Bool

	init(feature: FeatureFlag) {
		self.feature = feature
		self._isEnabled = Feature(feature)
	}

	var body: some View {
		Toggle(isOn: $isEnabled) {
			switch feature {
			case .useShortKeyframeInterval:
				Text("Use short keyframe interval")
			case .remoteControlServer:
				Text("Remote control server enabled")
			case .ndiAudio:
				Text("NDI audio enabled")
			case .videoPreviews:
				Text("Video previews enabled")
			case .audioMeters:
				Text("Audio meters enabled")
			case .recordingDuration:
				Text("Show recording duration")
			}
		}
	}
}

#Preview {
	FeaturesSettingsView()
}
