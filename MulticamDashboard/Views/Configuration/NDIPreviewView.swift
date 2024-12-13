import SwiftUI

struct NDIPreviewView: View {
	var name: String

	@State private var receiver = NDIReceiver()

	var body: some View {
		Text("Hello, World!")
			.task(id: name) {
				guard let receiver else {
					return
				}
				
				print("receiver")

				await receiver.connect(name: name)
				
				print("connected")

				while !Task.isCancelled {
					let frame = receiver.capture()
					
					switch frame {
					case .video(let frame):
						print("video", frame)
						// convert to image
						
						
					default:
						break
					}

					await Task.yield()
				}
				
				print("cancelled")
			}
	}
}

#Preview {
	NDIPreviewView(name: "")
}
