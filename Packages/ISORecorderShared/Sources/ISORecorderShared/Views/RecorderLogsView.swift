import ISORecorderProtocol
import ISORemoteFeature
import SwiftUI

public struct RecorderLogsView: View {
	@State private var entries: [LogEntry] = []
	@State private var metrics: ProcessMetrics?
	@State private var error: String?
	public init() {}
	public var body: some View {
		LogViewer(entries: entries, metrics: metrics, connection: error ?? "ISORecorder")
			.frame(minWidth: 540, minHeight: 300)
			.task {
				do {
					for await batch in try await LogStore.shared.subscribe(currentFile: currentLogFileURL()) {
						entries.append(contentsOf: batch)
						if entries.count > 500 { entries.removeFirst(entries.count - 500) }
					}
				} catch { self.error = error.localizedDescription }
			}
			.task { for await sample in ProcessMetricsSampler().samples() {
				metrics = sample
			} }
	}
}
