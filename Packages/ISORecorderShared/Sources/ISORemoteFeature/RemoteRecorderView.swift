import ISORecorderProtocol
import NDI
import SwiftUI

public struct RemoteRecorderView: View {
	@Bindable private var model: RemoteRecorderModel
	@Environment(\.openWindow) private var openWindow
	@SceneStorage("remoteSidebarVisible") private var sidebarVisible = true
	@State private var columnVisibility = NavigationSplitViewVisibility.automatic
	#if os(iOS)
		@Environment(\.horizontalSizeClass) private var sizeClass
	#endif
	public init(model: RemoteRecorderModel) { self.model = model }
	public var body: some View {
		Group {
			#if os(iOS)
				if sizeClass == .compact {
					NavigationStack {
						Group { if model.selectedID == nil { browser } else { dashboard } }
							.toolbar {
								if model.selectedID != nil {
									ToolbarItem(placement: .topBarLeading) { Button("Recorders", systemImage: "chevron.left") { model.select(nil) } }
								}
							}
							.navigationDestination(isPresented: $model.showsLogs) { RemoteLogsView(model: model) }
					}
				} else { splitView }
			#else
				splitView.frame(minWidth: 640, minHeight: 420)
			#endif
		}
		.sheet(isPresented: $model.isRenamingSection) { RenameSectionView(model: model) }
	}

	private var splitView: some View {
		NavigationSplitView(columnVisibility: $columnVisibility) {
			browser.navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 350)
		} detail: {
			#if os(macOS)
				dashboard
			#else
				NavigationStack {
					dashboard.navigationDestination(isPresented: $model.showsLogs) { RemoteLogsView(model: model) }
				}
			#endif
		}
		.onAppear { columnVisibility = sidebarVisible ? .all : .detailOnly }
		.onChange(of: columnVisibility) { _, visibility in sidebarVisible = visibility != .detailOnly }
	}

	private var browser: some View {
		List(selection: Binding(get: { model.selectedID }, set: { model.select($0) })) {
			ForEach(model.recorders) { recorder in
				VStack(alignment: .leading, spacing: 3) {
					Label(recorder.name, systemImage: "desktopcomputer")
					Text(recorder.id.uuidString.prefix(8)).font(.caption).foregroundStyle(.secondary)
				}
				.tag(recorder.id)
				.accessibilityLabel("\(recorder.name), recorder \(recorder.id.uuidString.prefix(8))")
			}
		}
		.navigationTitle("Recorders")
		.overlay {
			if model.recorders.isEmpty {
				if let error = model.errorMessage {
					ContentUnavailableView {
						Label("Couldn’t Find Recorders", systemImage: "network")
					} description: { Text(error) } actions: { Button("Search Again") { model.reconnect() } }
				} else {
					ContentUnavailableView("Looking for Recorders", systemImage: "network", description: Text("Open ISORecorder with remote control enabled on the same local network."))
				}
			}
		}
	}

	var dashboard: some View {
		VStack(spacing: 0) {
			if model.selectedID != nil {
				HStack {
					Label(model.connectionState.rawValue, systemImage: model.isConnected ? "network" : "wifi.slash")
					if !model.isConnected, model.snapshot != nil { Text("Showing last known state").foregroundStyle(.secondary) }
					Spacer()
					if !model.isConnected { Button("Reconnect") { model.reconnect() } }
				}
				.font(.callout).padding()
				Divider()
			}
			if let snapshot = model.snapshot {
				ScrollView {
					VStack(alignment: .leading, spacing: 16) {
						HStack(alignment: .firstTextBaseline) {
							VStack(alignment: .leading, spacing: 4) {
								Text(snapshot.sectionName.isEmpty ? "Untitled Section" : snapshot.sectionName).font(.title2).textSelection(.enabled)
								Text(snapshot.state.rawValue.capitalized).foregroundStyle(model.isRecording ? .red : .secondary)
							}
							Spacer()
							Button("Rename Section", systemImage: "pencil") { model.isRenamingSection = true }.labelStyle(.iconOnly).disabled(!model.canControl).help("Rename the current section")
						}
						if snapshot.fallbackDirectoryWarning { Label("Using the fallback recording folder", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
						LazyVGrid(columns: [.init(.adaptive(minimum: 260), spacing: 16, alignment: .top)], spacing: 16) {
							ForEach(snapshot.sources) { source in RemoteSourceTile(source: source, player: model.isConnected ? model.players[source.id] : nil) }
						}
						if snapshot.sources.isEmpty { ContentUnavailableView("No Sources", systemImage: "video", description: Text("Add recording sources in ISORecorder.")) }
						VStack(alignment: .leading, spacing: 5) {
							Text(snapshot.recordingDirectory).textSelection(.enabled)
							if let available = snapshot.storage.availableBytes { Text("\(available.formatted(.byteCount(style: .file))) available") }
							if let error = snapshot.storage.error { Text(error).foregroundStyle(.orange) }
							if let endpoint = snapshot.proPresenterEndpoint { Text("ProPresenter: \(snapshot.proPresenterState) · \(endpoint)") }
							Link("NDI®", destination: URL(string: "https://ndi.video")!)
							Text("NDI® is a registered trademark of Vizrt NDI AB.")
						}
						.font(.caption).foregroundStyle(.secondary)
					}
					.padding()
				}
			} else {
				ContentUnavailableView(model.selectedID == nil ? "Select a Recorder" : model.connectionState.rawValue, systemImage: "desktopcomputer", description: Text(model.selectedID == nil ? "Choose an ISORecorder on your local network." : "The dashboard appears when the recorder connects."))
			}
			if let error = model.errorMessage {
				HStack {
					Label(error, systemImage: "exclamationmark.triangle").textSelection(.enabled)
					Spacer()
					Button("Dismiss", systemImage: "xmark") { model.errorMessage = nil }.labelStyle(.iconOnly)
				}.font(.callout).padding().background(.bar)
			}
		}
		.navigationTitle(model.selectedID == nil ? "ISORemote" : model.selectedName)
		.toolbar {
			ToolbarItemGroup {
				Button(model.isRecording ? "Stop" : "Record", systemImage: model.isRecording ? "stop.fill" : "record.circle") { model.setRecordingActive(!model.isRecording) }.disabled(!model.canControl).help(model.isRecording ? "Stop recording" : "Start recording")
				Button("Chop", systemImage: "scissors") { model.chop() }.disabled(!model.canControl || !model.isRecording).help("Begin a new recording segment")
				Button("Logs", systemImage: "text.alignleft") {
					#if os(macOS)
						openWindow(id: "remote-logs")
					#else
						model.showsLogs = true
					#endif
				}.disabled(model.selectedID == nil).help("Show recorder logs")
			}
		}
	}
}

private struct RemoteSourceTile: View {
	var source: RemoteSource
	var player: NDIPlayer?
	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			if source.hasVideo {
				Group {
					if let player { NDIView(player: player) }
					else { Rectangle().fill(.black).overlay { Image(systemName: "video.slash").foregroundStyle(.white.secondary) } }
				}
				.aspectRatio(source.aspectRatio, contentMode: .fit).accessibilityLabel("\(source.name) video preview")
			}
			HStack {
				Text(source.name).font(.headline).lineLimit(2)
				Spacer()
				Text(Duration.seconds(source.duration ?? 0).formatted(.time(pattern: .hourMinuteSecond))).monospacedDigit().foregroundStyle(.secondary)
			}
			if source.status != .idle && source.status != .recording {
				Label {
					Text(source.status.message).foregroundStyle(.primary)
				} icon: {
					Image(systemName: source.status == .waiting ? "clock" : "exclamationmark.triangle.fill")
						.foregroundStyle(source.status == .waiting ? Color.secondary : .orange)
				}.font(.callout)
			}
			ForEach(source.audio.levels.indices, id: \.self) { index in
				HStack {
					Text("\(index + 1)").font(.caption2).foregroundStyle(.secondary)
					ProgressView(value: Double(max(-60, min(0, source.audio.levels[index] ?? -60)) + 60), total: 60).tint(.green)
					Text(source.audio.peaks.indices.contains(index) ? source.audio.peaks[index].map { String(format: "%.0f", $0) } ?? "—" : "—")
						.font(.caption2).monospacedDigit()
						.fixedSize(horizontal: true, vertical: false)
						.frame(minWidth: 25, alignment: .trailing)
				}.accessibilityLabel("\(source.name) audio channel \(index + 1)")
			}
		}
		.padding(12).background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 8))
	}
}

private struct RenameSectionView: View {
	var model: RemoteRecorderModel
	@Environment(\.dismiss) private var dismiss
	@State private var name = ""
	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			Text("Rename Section").font(.headline)
			TextField("Section name", text: $name).textFieldStyle(.roundedBorder).onSubmit { save() }
			HStack {
				Spacer()
				Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
				Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(!model.canControl)
			}
		}.padding().frame(minWidth: 300).onAppear { name = model.snapshot?.sectionName ?? "" }
	}

	private func save() { guard model.canControl else { return }; model.setSectionName(name); dismiss() }
}

#if os(macOS)
	public struct RemoteRecorderCommands: Commands {
		var model: RemoteRecorderModel
		@Environment(\.openWindow) private var openWindow
		public init(model: RemoteRecorderModel) { self.model = model }
		public var body: some Commands {
			CommandMenu("Recording") {
				Button(model.isRecording ? "Stop Recording" : "Start Recording") { model.setRecordingActive(!model.isRecording) }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!model.canControl)
				Button("Chop") { model.chop() }.keyboardShortcut("k", modifiers: [.command, .shift]).disabled(!model.canControl || !model.isRecording)
				Button("Rename Section…") { model.isRenamingSection = true }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!model.canControl)
				Divider()
				Button("Reconnect") { model.reconnect() }.keyboardShortcut("r", modifiers: [.command, .option]).disabled(model.selectedID == nil)
				Button("Show Logs") { openWindow(id: "remote-logs") }.keyboardShortcut("l", modifiers: [.command, .shift]).disabled(model.selectedID == nil)
			}
			SidebarCommands()
		}
	}
#endif
