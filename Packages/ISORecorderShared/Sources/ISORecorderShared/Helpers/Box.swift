//
//  SwiftUIView.swift
//  ISORecorderShared
//
//  Created by David Beck on 1/10/26.
//

import SwiftUI

/// A SwiftUI wrapper around `NSBox`.
public struct Box<Content>: View where Content: View {
	private let content: Content

	public init(@ViewBuilder content: () -> Content) {
		self.content = content()
	}

	public var body: some View {
		BoxContent(content: { content.padding() })
	}
}

private struct BoxContent<Content>: NSViewRepresentable where Content: View {
	private let content: Content

	init(@ViewBuilder content: () -> Content) {
		self.content = content()
	}
	
	func makeCoordinator() -> Coordinator {
		Coordinator()
	}

	func makeNSView(context: Context) -> NSBox {
		let box = NSBox()
		box.titlePosition = .noTitle
		box.contentViewMargins = NSSize(width: 0, height: 0)

		let contentView = NSHostingView(rootView: content)
		contentView.wantsLayer = true
		contentView.layer?.cornerRadius = 4
		contentView.layer?.masksToBounds = true
		box.contentView = contentView
		
		context.coordinator.contentView = contentView
		
		return box
	}
	
	func updateNSView(_ box: NSBox, context: Context) {
		context.coordinator.contentView?.rootView = content
	}
	
	final class Coordinator {
		var contentView: NSHostingView<Content>?
	}
}

#Preview {
	Box {
		Text("Hello World!")
	}
	.padding()
}
