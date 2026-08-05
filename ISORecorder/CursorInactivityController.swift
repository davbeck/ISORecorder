import AppKit
import Dependencies

@MainActor
final class CursorInactivityController: NSResponder {
	static let shared = CursorInactivityController()

	private static let inactivityDuration: Duration = .seconds(2)
	private static let mainWindowIdentifier = NSUserInterfaceItemIdentifier("main")

	@Dependency(\.continuousClock) private var clock

	private var eventMonitor: Any?
	private var hideTask: Task<Void, Never>?
	private var isCursorHidden = false
	private var previouslyAcceptedMouseMovedEvents = false
	private weak var trackingView: NSView?
	private var trackingArea: NSTrackingArea?
	private weak var window: NSWindow?

	func start() {
		guard eventMonitor == nil else { return }

		NotificationCenter.default.addObserver(
			self,
			selector: #selector(windowDidBecomeKey(_:)),
			name: NSWindow.didBecomeKeyNotification,
			object: nil,
		)
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(windowDidResignKey(_:)),
			name: NSWindow.didResignKeyNotification,
			object: nil,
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
			guard event.window?.identifier == Self.mainWindowIdentifier else { return event }
			self?.track(window: event.window)
			self?.restartHideTask()
			return event
		}
	}

	private func track(window: NSWindow?) {
		guard window !== self.window else { return }

		stopTrackingWindow()
		guard let window else { return }

		self.window = window
		previouslyAcceptedMouseMovedEvents = window.acceptsMouseMovedEvents
		window.acceptsMouseMovedEvents = true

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
		window?.acceptsMouseMovedEvents = previouslyAcceptedMouseMovedEvents

		if let trackingArea {
			trackingView?.removeTrackingArea(trackingArea)
		}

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
		guard let window = notification.object as? NSWindow else { return }
		guard window.identifier == Self.mainWindowIdentifier else { return }

		track(window: window)
		guard window.frame.contains(NSEvent.mouseLocation) else { return }
		restartHideTask()
	}

	@objc private func windowDidResignKey(_ notification: Notification) {
		guard notification.object as? NSWindow === window else { return }
		stopTrackingWindow()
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
