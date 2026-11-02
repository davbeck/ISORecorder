import ISORecorderProtocol
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
	import AppKit
#else
	import UIKit
#endif

public struct LogViewer: View {
	public var entries: [LogEntry]
	public var metrics: ProcessMetrics?
	public var connection: String
	@State private var search = ""
	@State private var level: LogLevel?
	@State private var followLive = true
	@State private var selection: Set<UInt64> = []
	@State private var exporting = false
	@State private var exportError: String?
	public init(entries: [LogEntry], metrics: ProcessMetrics?, connection: String) {
		self.entries = entries; self.metrics = metrics; self.connection = connection
	}

	private var visible: [LogEntry] {
		entries.filter { (level == nil || $0.level == level) && (search.isEmpty || $0.message.localizedStandardContains(search)) }
	}

	private var text: String { visible.map(\.text).joined(separator: "\n") }
	public var body: some View {
		VStack(spacing: 0) {
			HStack {
				Text(connection)
				Spacer()
				if let metrics {
					Text("CPU \(metrics.cpuPercent, specifier: "%.1f")%")
					Text("Memory \(Int64(clamping: metrics.memoryBytes).formatted(.byteCount(style: .memory)))")
				}
			}
			.font(.caption).monospacedDigit().foregroundStyle(.secondary).padding()
			Divider()
			ScrollViewReader { proxy in
				List(selection: $selection) {
					ForEach(visible) { entry in
						VStack(alignment: .leading, spacing: 3) {
							HStack {
								Text(entry.timestamp, format: .dateTime.hour().minute().second())
								Text(entry.level.rawValue.uppercased()).foregroundStyle(color(entry.level))
							}
							.font(.caption).foregroundStyle(.secondary)
							Text(entry.message).font(.system(.body, design: .monospaced)).textSelection(.enabled)
						}
						.tag(entry.id)
						.contextMenu { Button("Copy Entry") { copy(entry.text) } }
					}
				}
				.overlay { if entries.isEmpty { ContentUnavailableView("No Logs", systemImage: "text.alignleft", description: Text("Recent recorder logs appear here, followed by new entries.")) } }
				.onChange(of: visible.last?.id) { _, id in if followLive, let id { proxy.scrollTo(id, anchor: .bottom) } }
			}
		}
		.navigationTitle("Logs")
		.searchable(text: $search, prompt: "Search logs")
		.toolbar {
			ToolbarItemGroup {
				Picker("Level", selection: $level) {
					Text("All Levels").tag(nil as LogLevel?)
					ForEach(LogLevel.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
				}
				Toggle("Follow Live", isOn: $followLive).help("Scroll to new log entries")
				Menu {
					Button("Copy Selected") { copy(visible.filter { selection.contains($0.id) }.map(\.text).joined(separator: "\n")) }.disabled(selection.isEmpty)
					Button("Copy All Visible") { copy(text) }.disabled(visible.isEmpty)
					#if os(macOS)
						Button("Save Logs…") { exporting = true }.disabled(visible.isEmpty)
					#else
						ShareLink("Share Logs", item: text).disabled(visible.isEmpty)
					#endif
				} label: { Label("Log Actions", systemImage: "ellipsis.circle") }
			}
		}
		#if os(macOS)
		.fileExporter(isPresented: $exporting, document: LogDocument(text: text), contentType: .plainText, defaultFilename: "ISORecorder.log") { result in
			if case let .failure(error) = result { exportError = error.localizedDescription }
		}
		#endif
		.alert("Couldn’t Save Logs", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) { Button("OK") { exportError = nil } } message: { Text(exportError ?? "") }
	}

	private func color(_ level: LogLevel) -> Color {
		switch level { case .debug: .secondary; case .info: .primary; case .warning: .orange; case .error: .red }
	}

	private func copy(_ text: String) {
		#if os(macOS)
			NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
		#else
			UIPasteboard.general.string = text
		#endif
	}
}

private struct LogDocument: FileDocument {
	static var readableContentTypes: [UTType] { [.plainText] }
	var text: String
	init(text: String) { self.text = text }
	init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
	func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { .init(regularFileWithContents: Data(text.utf8)) }
}

public struct RemoteLogsView: View {
	@Bindable private var model: RemoteRecorderModel
	public init(model: RemoteRecorderModel) { self.model = model }
	public var body: some View {
		LogViewer(entries: model.logs, metrics: model.metrics, connection: "\(model.selectedName) · \(model.connectionState.rawValue)")
			.onAppear { model.beginLogs() }
			.onDisappear { model.endLogs() }
	}
}
