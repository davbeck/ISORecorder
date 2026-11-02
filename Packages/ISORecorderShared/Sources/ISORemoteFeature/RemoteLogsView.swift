import ISORecorderLogUI
import SwiftUI

public struct RemoteLogsView: View {
	@Bindable private var model: RemoteRecorderModel
	public init(model: RemoteRecorderModel) { self.model = model }
	public var body: some View {
		LogViewer(entries: model.logs, metrics: model.metrics, connection: "\(model.selectedName) · \(model.connectionState.rawValue)")
			.onAppear { model.beginLogs() }
			.onDisappear { model.endLogs() }
	}
}
