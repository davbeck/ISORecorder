import AppKit
import SwiftUI

public protocol CALayerRepresentable: View {
	/// The type of view to present.
	associatedtype CALayerType: CALayer

	/// Creates the view object and configures its initial state.
	///
	/// You must implement this method and use it to create your view object.
	/// Configure the view using your app's current data and contents of the
	/// `context` parameter. The system calls this method only once, when it
	/// creates your view for the first time. For all subsequent updates, the
	/// system calls the ``CALayerRepresentable/updateCALayer(_:context:)``
	/// method.
	///
	/// - Parameter context: A context structure containing information about
	///   the current state of the system.
	///
	/// - Returns: Your AppKit view configured with the provided information.
	@MainActor func makeCALayer(context: Self.Context) -> Self.CALayerType

	/// Updates the state of the specified view with new information from
	/// SwiftUI.
	///
	/// When the state of your app changes, SwiftUI updates the portions of your
	/// interface affected by those changes. SwiftUI calls this method for any
	/// changes affecting the corresponding AppKit view. Use this method to
	/// update the configuration of your view to match the new state information
	/// provided in the `context` parameter.
	///
	/// - Parameters:
	///   - cLayer: Your custom view object.
	///   - context: A context structure containing information about the current
	///     state of the system.
	@MainActor func updateCALayer(_ caLayer: Self.CALayerType, context: Self.Context)

	/// Cleans up the presented AppKit view (and coordinator) in anticipation of
	/// their removal.
	///
	/// Use this method to perform additional clean-up work related to your
	/// custom view. For example, you might use this method to remove observers
	/// or update other parts of your SwiftUI interface.
	///
	/// - Parameters:
	///   - cLayer: Your custom view object.
	///   - coordinator: The custom coordinator you use to communicate changes
	///     back to SwiftUI. If you do not use a custom coordinator instance, the
	///     system provides a default instance.
	@MainActor static func dismantleCALayer(_ caLayer: Self.CALayerType, coordinator: Self.Coordinator)

	/// Given a proposed size, returns the preferred size of the composite view.
	///
	/// This method may be called more than once with different proposed sizes
	/// during the same layout pass. SwiftUI views choose their own size, so one
	/// of the values returned from this function will always be used as the
	/// actual size of the composite view.
	///
	/// - Parameters:
	///   - proposal: The proposed size for the view.
	///   - cLayer: Your custom view object.
	///   - context: A context structure containing information about the
	///     current state of the system.
	///
	/// - Returns: The composite size of the represented view controller.
	///   Returning a value of `nil` indicates that the system should use the
	///   default sizing algorithm.
	@MainActor func sizeThatFits(_ proposal: ProposedViewSize, caLayer: Self.CALayerType, context: Self.Context) -> CGSize?

	/// A type to coordinate with the view.
	associatedtype Coordinator = Void

	/// Creates the custom instance that you use to communicate changes from
	/// your view to other parts of your SwiftUI interface.
	///
	/// Implement this method if changes to your view might affect other parts
	/// of your app. In your implementation, create a custom Swift instance that
	/// can communicate with other parts of your interface. For example, you
	/// might provide an instance that binds its variables to SwiftUI
	/// properties, causing the two to remain synchronized. If your view doesn't
	/// interact with other parts of your app, you don't have to provide a
	/// coordinator.
	///
	/// SwiftUI calls this method before calling the
	/// ``NSViewRepresentable/makeNSView(context:)`` method. The system provides
	/// your coordinator instance either directly or as part of a context
	/// structure when calling the other methods of your representable instance.
	@MainActor func makeCoordinator() -> Self.Coordinator

	typealias Context = CALayerRepresentableContext<Self>
}

public extension CALayerRepresentable {
	/// Cleans up the presented AppKit view (and coordinator) in anticipation of
	/// their removal.
	@MainActor static func dismantleCALayer(_ caLayer: Self.CALayerType, coordinator: Self.Coordinator) {}

	/// Given a proposed size, returns the preferred size of the composite view.
	///
	/// This method may be called more than once with different proposed sizes
	/// during the same layout pass. SwiftUI views choose their own size, so one
	/// of the values returned from this function will always be used as the
	/// actual size of the composite view.
	///
	/// - Parameters:
	///   - proposal: The proposed size for the view.
	///   - cLayer: Your custom view object.
	///   - context: A context structure containing information about the
	///     current state of the system.
	///
	/// - Returns: The composite size of the represented view controller.
	///   Returning a value of `nil` indicates that the system should use the
	///   default sizing algorithm.
	@MainActor func sizeThatFits(_ proposal: ProposedViewSize, caLayer: Self.CALayerType, context: Self.Context) -> CGSize? {
		nil
	}

	var body: some View {
		CALayerHost(representable: self)
	}
}

public extension CALayerRepresentable where Self.Coordinator == () {
	/// Creates a `Coordinator` instance to coordinate with the `NSView`.
	///
	/// `Coordinator` can be accessed via `Context`.
	@MainActor func makeCoordinator() -> Self.Coordinator {
		()
	}
}

/// Contextual information about the state of the system that you use to create
/// and update your AppKit view.
///
/// An ``NSViewRepresentableContext`` structure contains details about the
/// current state of the system. When creating and updating your view, the
/// system creates one of these structures and passes it to the appropriate
/// method of your custom ``NSViewRepresentable`` instance. Use the information
/// in this structure to configure your view. For example, use the provided
/// environment values to configure the appearance of your view. Don't create
/// this structure yourself.
@MainActor public struct CALayerRepresentableContext<View: CALayerRepresentable> {
	let platformContext: NSViewRepresentableContext<CALayerHost<View>>

	init(_ platformContext: NSViewRepresentableContext<CALayerHost<View>>) {
		self.platformContext = platformContext
	}

	/// An instance you use to communicate your AppKit view's behavior and state
	/// out to SwiftUI objects.
	///
	/// The coordinator is a custom instance you define. When updating your
	/// view, communicate changes to SwiftUI by updating the properties of your
	/// coordinator, or by calling relevant methods to make those changes. The
	/// implementation of those properties and methods are responsible for
	/// updating the appropriate SwiftUI values. For example, you might define a
	/// property in your coordinator that binds to a SwiftUI value, as shown in
	/// the following code example. Changing the property updates the value of
	/// the corresponding SwiftUI variable.
	///
	///     class Coordinator: NSObject {
	///        @Binding var rating: Int
	///        init(rating: Binding<Int>) {
	///           $rating = rating
	///        }
	///     }
	///
	/// To create and configure your custom coordinator, implement the
	/// ``NSViewControllerRepresentable/makeCoordinator()`` method of your
	/// ``NSViewControllerRepresentable`` object.
	@MainActor public var coordinator: View.Coordinator {
		platformContext.coordinator
	}

	/// The current transaction.
	@MainActor public var transaction: Transaction {
		platformContext.transaction
	}

	/// Environment data that describes the current state of the system.
	///
	/// Use the environment values to configure the state of your view when
	/// creating or updating it.
	@MainActor public var environment: EnvironmentValues {
		platformContext.environment
	}
}

public extension CALayerRepresentableContext {
	/// Animates changes using the animation in the current transaction.
	///
	/// This combines
	/// <doc://com.apple.documentation/documentation/appkit/nsanimationcontext/4433144-animate>
	/// with the current transaction's animation. When you start a SwiftUI
	/// animation using ``SwiftUI/withAnimation(_:_:)`` and have a mutated
	/// SwiftUI state that causes the representable object to update, use
	/// this method to animate changes in the representable object using the
	/// same `Animation` timing.
	///
	///     struct ContentView: View {
	///         @State private var isCollapsed = false
	///         var body: some View {
	///             ZStack {
	///                 MyDetailView(isCollapsed: isCollapsed)
	///                 MyRepresentable(isCollapsed: $isCollapsed)
	///                 Button("Collapse Content") {
	///                     withAnimation(.bouncy) {
	///                         isCollapsed = true
	///                     }
	///                 }
	///             }
	///         }
	///     }
	///
	///     struct MyRepresentable: NSViewRepresentable {
	///         @Binding var isCollapsed: Bool
	///
	///         func updateNSView(_ nsView: NSViewType, context: Context) {
	///             if isCollapsed && !nsView.isCollapsed {
	///                 context.animate {
	///                     nsView.collapseSubview()
	///                     nsView.layoutSubtreeIfNeeded()
	///                 }
	///             }
	///         }
	///     }
	///
	///
	/// - Parameters:
	///   - changes: A closure that changes animatable properties.
	///   - completion: A closure to execute after the animation completes.
	@MainActor func animate(changes: () -> Void, completion: (() -> Void)? = nil) {
		platformContext.animate(changes: changes, completion: completion)
	}
}

extension CALayerRepresentableContext: Sendable {}

struct CALayerHost<Representable: CALayerRepresentable>: NSViewRepresentable {
	typealias NSViewType = LayerHostView

	var representable: Representable

	func makeNSView(context: Context) -> LayerHostView {
		LayerHostView(representable: representable, context: .init(context))
	}

	func updateNSView(_ nsView: LayerHostView, context: Context) {
		nsView.update(representable: representable, context: .init(context))
	}

	static func dismantleNSView(_ nsView: LayerHostView, coordinator: Coordinator) {
		nsView.dismantle(coordinator: coordinator)
	}

	func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerHostView, context: Context) -> CGSize? {
		representable.sizeThatFits(proposal, caLayer: nsView.representedLayer, context: .init(context))
	}

	func makeCoordinator() -> Representable.Coordinator {
		representable.makeCoordinator()
	}

	public class LayerHostView: NSView {
		var representable: Representable
		var context: Representable.Context

		let representedLayer: Representable.CALayerType

		init(
			representable: Representable,
			context: Representable.Context
		) {
			self.representable = representable
			self.context = context

			self.representedLayer = representable.makeCALayer(context: context)

			super.init(frame: .zero)

			self.wantsLayer = true
		}

		@available(*, unavailable)
		required init?(coder: NSCoder) {
			fatalError("init(coder:) has not been implemented")
		}

		fileprivate func update(
			representable: Representable,
			context: Representable.Context
		) {
			self.representable = representable
			self.context = context

			representable.updateCALayer(representedLayer, context: context)
		}

		fileprivate func dismantle(coordinator: Coordinator) {
			Representable.dismantleCALayer(representedLayer, coordinator: coordinator)
		}

		override public var wantsUpdateLayer: Bool {
			true
		}

		override public func makeBackingLayer() -> CALayer {
			representedLayer
		}

		override public func updateLayer() {
			representable.updateCALayer(representedLayer, context: context)
		}
	}
}
