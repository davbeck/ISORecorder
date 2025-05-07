internal import SFSafeSymbols
import SwiftUI

public struct MenuBarIcon: View {
	public var isActive: Bool

	public init(isActive: Bool) {
		self.isActive = isActive
	}

	private var image: NSImage {
		var configuration = NSImage.SymbolConfiguration(textStyle: .body)

		if isActive {
			configuration = configuration
				.applying(.init(hierarchicalColor: .systemRed))
		}

		let image = NSImage(
			systemSymbol: .recordCircle,
			accessibilityDescription: nil
		)

		return image.withSymbolConfiguration(configuration) ?? image
	}

	public var body: some View {
		Image(nsImage: image)
	}
}

#Preview {
	@Previewable @State var isActive = false

	HStack {
		MenuBarIcon(isActive: isActive)

		Toggle(isOn: $isActive) {
			Text("isActive")
		}
	}
	.padding()
}
