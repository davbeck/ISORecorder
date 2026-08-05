import AppKit
import Dependencies
import SwiftUI

struct CursorInactivityView: NSViewRepresentable {
	func makeCoordinator() -> CursorInactivityController {
		CursorInactivityController()
	}

	func makeNSView(context: Context) -> WindowTrackingView {
		let view = WindowTrackingView()
		view.windowDidChange = context.coordinator.track(window:)
		return view
	}

	func updateNSView(_ nsView: WindowTrackingView, context: Context) {}

	static func dismantleNSView(_ nsView: WindowTrackingView, coordinator: CursorInactivityController) {
		coordinator.track(window: nil)
	}
}

final class WindowTrackingView: NSView {
	var windowDidChange: ((NSWindow?) -> Void)?

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		windowDidChange?(window)
	}

	override func hitTest(_ point: NSPoint) -> NSView? {
		nil
	}
}

@MainActor
final class CursorInactivityController: NSResponder {
	private static let inactivityDuration: Duration = .seconds(2)

	@Dependency(\.continuousClock) private var clock

	private var eventMonitor: Any?
	private var hideTask: Task<Void, Never>?
	private var isCursorHidden = false
	private var previouslyAcceptedMouseMovedEvents = false
	private weak var trackingView: NSView?
	private var trackingArea: NSTrackingArea?
	private weak var window: NSWindow?

	func track(window: NSWindow?) {
		guard window !== self.window else { return }

		stopTrackingWindow()
		guard let window else { return }

		self.window = window
		previouslyAcceptedMouseMovedEvents = window.acceptsMouseMovedEvents
		window.acceptsMouseMovedEvents = true

		NotificationCenter.default.addObserver(
			self,
			selector: #selector(windowDidBecomeKey(_:)),
			name: NSWindow.didBecomeKeyNotification,
			object: window,
		)
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(windowDidResignKey(_:)),
			name: NSWindow.didResignKeyNotification,
			object: window,
		)
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(applicationDidResignActive(_:)),
			name: NSApplication.didResignActiveNotification,
			object: nil,
		)

		eventMonitor = NSEvent.addLocalMonitorForEvents(
			matching: [
				.leftMouseDown,
				.leftMouseDragged,
				.mouseMoved,
				.otherMouseDown,
				.otherMouseDragged,
				.rightMouseDown,
				.rightMouseDragged,
			],
		) { [weak self] event in
			guard event.window === self?.window else { return event }
			self?.restartHideTask()
			return event
		}

		guard let trackingView = window.contentView?.superview else { return }
		self.trackingView = trackingView

		let trackingArea = NSTrackingArea(
			rect: .zero,
			options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
			owner: self,
			userInfo: nil,
		)
		trackingView.addTrackingArea(trackingArea)
		self.trackingArea = trackingArea
	}

	private func stopTrackingWindow() {
		cancelHideTask()
		NotificationCenter.default.removeObserver(self)

		if let eventMonitor {
			NSEvent.removeMonitor(eventMonitor)
		}
		window?.acceptsMouseMovedEvents = previouslyAcceptedMouseMovedEvents

		if let trackingArea {
			trackingView?.removeTrackingArea(trackingArea)
		}

		eventMonitor = nil
		trackingArea = nil
		trackingView = nil
		window = nil
	}

	override func mouseEntered(with event: NSEvent) {
		restartHideTask()
	}

	override func mouseMoved(with event: NSEvent) {
		restartHideTask()
	}

	override func mouseExited(with event: NSEvent) {
		cancelHideTask()
	}

	@objc private func windowDidBecomeKey(_ notification: Notification) {
		guard let window else { return }
		guard window.frame.contains(NSEvent.mouseLocation) else { return }
		restartHideTask()
	}

	@objc private func windowDidResignKey(_ notification: Notification) {
		guard notification.object as? NSWindow === window else { return }
		cancelHideTask()
	}

	@objc private func applicationDidResignActive(_ notification: Notification) {
		cancelHideTask()
	}

	private func restartHideTask() {
		showCursor()
		hideTask?.cancel()

		let clock = clock
		hideTask = Task { [weak self] in
			do {
				try await clock.sleep(for: Self.inactivityDuration)
			} catch {
				return
			}

			guard let self, let window, window.isKeyWindow else { return }
			hideCursor()
		}
	}

	private func cancelHideTask() {
		hideTask?.cancel()
		hideTask = nil
		showCursor()
	}

	private func hideCursor() {
		guard !isCursorHidden else { return }
		NSCursor.hide()
		isCursorHidden = true
	}

	private func showCursor() {
		guard isCursorHidden else { return }
		NSCursor.unhide()
		isCursorHidden = false
	}
}
