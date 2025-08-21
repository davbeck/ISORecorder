import NDI
import Sharing
import SwiftUI

extension Set {
	subscript(contains element: Element) -> Bool {
		get {
			self.contains(element)
		}
		set {
			if newValue {
				self.insert(element)
			} else {
				self.remove(element)
			}
		}
	}
}

struct ContentView: View {
	@Shared(.configuration) private var configuration

	@State private var isFileImporterPresented: Bool = false

	var body: some View {
		VStack {
			SourceList()

			ConfigurationAutomationSourceView(source: Binding($configuration).proPresenter)
			
			HStack {
				Text("Record to")
				
				Spacer()
				
				Text(configuration.recordingDirectory.path(percentEncoded: false))
					.foregroundStyle(.secondary)
				
				Button("Choose Folder") {
					isFileImporterPresented = true
				}
			}
		}
		.padding()
		.fileImporter(isPresented: $isFileImporterPresented, allowedContentTypes: [.folder]) { result in
			switch result {
			case let .success(url):
				$configuration.withLock {
					$0.recordingDirectory = url
				}
			case let .failure(error):
				print(error)
			}
		}
	}
}

private struct BoolComparator: SortComparator {
	typealias Compared = Bool

	func compare(_ lhs: Bool, _ rhs: Bool) -> ComparisonResult {
		switch (lhs, rhs) {
		case (true, false):
			order == .forward ? .orderedDescending : .orderedAscending
		case (false, true):
			order == .forward ? .orderedAscending : .orderedDescending
		default: .orderedSame
		}
	}

	var order: SortOrder = .forward
}

#Preview {
	ContentView()
}
