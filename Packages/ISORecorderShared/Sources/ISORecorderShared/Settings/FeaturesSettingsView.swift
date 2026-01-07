import os
import Sharing
import SwiftUI
import UniformTypeIdentifiers

struct FeaturesSettingsView: View {
	var body: some View {
		List {
			ForEach(Feature.allCases, id: \.self) { feature in
				FeatureToggle(feature: feature)
			}
		}
		.alternatingRowBackgrounds()
		.listStyle(.bordered)
		.padding()
	}
}

struct FeatureToggle: View {
	var feature: Feature

	@Shared private var isEnabled: Bool

	init(feature: Feature) {
		self.feature = feature
		self._isEnabled = Shared(.feature(feature))
	}

	var body: some View {
		Toggle(isOn: Binding($isEnabled)) {
			switch feature {
			case .useShortKeyframeInterval:
				Text("Use short keyframe interval")
			case .remoteControlServer:
				Text("Remote control server enabled")
			case .videoPreviews:
				Text("Video previews enabled")
			}
		}
	}
}

#Preview {
	FeaturesSettingsView()
}
