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

	@State private var finder = NDIFindManager.shared
	@State private var isFileImporterPresented: Bool = false
	
	var sources: [NDISource] {
		finder?.sources ?? []
	}

	var disconnectedSources: [String] {
		configuration.ndiSourceNames.sorted()
			.filter { input in
				!sources.contains(where: { $0.name == input })
			}
	}

	var body: some View {
		VStack {
			List {
				Section("NDI Sources") {
					ForEach(disconnectedSources, id: \.self) { input in
						Toggle("\(input) (Disconnected)", isOn: Binding($configuration).ndiSourceNames[contains: input])
					}

					ForEach(sources) { source in
						Toggle(source.name, isOn: Binding($configuration).ndiSourceNames[contains: source.name])
					}
				}
			}
			.listStyle(.bordered)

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
