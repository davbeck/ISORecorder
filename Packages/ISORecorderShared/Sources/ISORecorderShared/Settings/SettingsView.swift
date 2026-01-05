import SwiftUI
import SFSafeSymbols

public struct SettingsView: View {
	public init() {}

	public var body: some View {
		TabView {
			RecordSettingsView()
				.tabItem {
					Label("Record", systemSymbol: .recordingtape)
				}

			SourceList()
				.tabItem {
					Label("Sources", systemSymbol: .videoBadgeCheckmark)
				}

			AutomationSourceSettingsView()
				.tabItem {
					Label("ProPresenter", systemSymbol: .insetFilledRectangleAndPersonFilled)
				}
			
			FeaturesSettingsView()
				.tabItem {
					Label("Feature Flags", systemSymbol: .flagAndFlagFilledCrossed)
				}

			// Streaming Encoder (maybe part of automation tab?)

			// Boxcast
		}
		.frame(width: 450, height: 250)
	}
}

#Preview {
	SettingsView()
}
