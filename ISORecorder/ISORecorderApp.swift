import Dependencies
import ISORecorderShared
import IssueReporting
import Sentry
import ServiceManagement
import SFSafeSymbols
import SwiftUI

@MainActor
private final class ISORecorderAppDelegate: NSObject, NSApplicationDelegate {
	@Dependency(\.recordingManager) private var manager

	private var terminationTask: Task<Void, Never>?

	func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
		guard terminationTask == nil else { return .terminateLater }

		terminationTask = Task { [manager] in
			await manager.stop()
			@Dependency(\.remoteControlServer) var remote
			await remote.stop()
			sender.reply(toApplicationShouldTerminate: true)
		}
		return .terminateLater
	}
}

@main
struct ISORecorderApp: App {
	@NSApplicationDelegateAdaptor(ISORecorderAppDelegate.self) private var appDelegate
	@Environment(\.openWindow) private var openWindow
	@Dependency(\.recordingManager) private var manager
	@Dependency(\.remoteControlServer) private var remoteControlServer

	@Feature(.remoteControlServer) private var remoteControlServerEnabled
	@State private var isQuitting = false

	init() {
		SentrySDK.start { options in
			options.dsn = "https://556891b6c6d541e1e449cb3db6c66b6b@o4504271598583808.ingest.us.sentry.io/4509109948186624"
//					options.debug = true // Enabled debug when first installing is always helpful
			options.sendDefaultPii = true
		}

		Task { [manager] in
			await manager.start()
		}

		if remoteControlServerEnabled {
			Task { [remoteControlServer] in
				await remoteControlServer.start()
			}
		}

//			do {
//				try SMAppService.mainApp.register()
//			} catch {
//				reportIssue("failed to register app service: \(error)")
//			}
	}

	var body: some Scene {
		Window("ISO Recorder", id: "main") {
			ContentView()
				.preferredColorScheme(.dark)
				.windowFullScreenBehavior(.enabled)
				.background(CursorInactivityView())
		}
		.defaultWindowPlacement { content, context in
			WindowPlacement(.center, size: CGSize(width: 1024, height: 600))
		}
		.commands {
			CommandGroup(after: .windowArrangement) {
				Button("Show Logs") { openWindow(id: "logs") }.keyboardShortcut("l", modifiers: [.command, .shift])
			}
			CommandGroup(replacing: .appTermination) {
				Button("Quit ISORecorder") {
					quit()
				}
				.keyboardShortcut("q")
				.disabled(isQuitting)
			}
		}

		Window("ISORecorder Logs", id: "logs") { RecorderLogsView() }
			.defaultSize(width: 900, height: 550)

		MenuBarExtra {
			Section {
				Button("Open ISO Recorder") {
					openWindow(id: "main")
				}

				Button("Show Logs") { openWindow(id: "logs") }

				Button("Open Recordings Directory") {
					NSWorkspace.shared.selectFile(
						nil,
						inFileViewerRootedAtPath: manager.recordingDirectory.path(percentEncoded: false),
					)
				}
			}

			Section {
				if manager.isStartingRecording {
					ProgressView("Starting Recording…")
						.controlSize(.small)
				} else if manager.isStoppingRecording {
					ProgressView("Stopping Recording…")
						.controlSize(.small)
				} else if manager.isActive {
					Button("Stop Recording") {
						Task { await manager.setActive(false) }
					}
				} else {
					Button("Start Recording") {
						Task { await manager.setActive(true) }
					}
				}
			}

			Button("Quit") {
				quit()
			}
			.disabled(isQuitting)
		} label: {
			MenuBarIcon(isActive: manager.isActive)
		}

		Settings {
			SettingsView()
		}
	}

	private func quit() {
		guard !isQuitting else { return }
		isQuitting = true
		NSApplication.shared.terminate(nil)
	}
}
