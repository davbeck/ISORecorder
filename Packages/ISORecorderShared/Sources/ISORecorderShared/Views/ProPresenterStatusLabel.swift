import ProPresenter
import SwiftUI

struct ProPresenterStatusLabel: View {
	var client: ProPresenterClient

	var body: some View {
		HStack {
			Group {
				switch client.watchStatus {
				case .waiting:
					Circle().fill(Color.orange)
						.help("Waiting to connect")
				case .watching:
					Circle().fill(Color.green)
						.help("Connected")
				case let .failed(error):
					Circle().fill(Color.red)
						.help(error.localizedDescription)
				}
			}
			.frame(width: 12, height: 12)

			switch client.watchStatus {
			case .waiting:
				Text("Waiting to connect")
			case .watching:
				Text("Connected")
			case let .failed(error):
				Text(error.localizedDescription)
			}
		}
		.foregroundStyle(.secondary)
	}
}
