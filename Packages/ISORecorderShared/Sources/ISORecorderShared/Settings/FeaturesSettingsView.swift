import os
import Sharing
import SwiftUI
import UniformTypeIdentifiers

struct FeaturesSettingsView: View {
	@Shared(.useShortKeyframeInterval) private var useShortKeyframeInterval

	var body: some View {
		List {
			Toggle("Use short keyframe interval", isOn: Binding($useShortKeyframeInterval))
		}
		.alternatingRowBackgrounds()
		.listStyle(.bordered)
		.padding()
	}
}

#Preview {
	FeaturesSettingsView()
}
