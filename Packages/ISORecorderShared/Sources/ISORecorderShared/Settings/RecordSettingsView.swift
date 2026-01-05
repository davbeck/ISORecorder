import os
import Sharing
import SwiftUI
import UniformTypeIdentifiers

struct RecordSettingsView: View {
	@Shared(.configuration) private var configuration

	@State private var isFileImporterPresented: Bool = false

	var body: some View {
		Form {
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
				log.error("failed to import file", error)
			}
		}
	}
}

#Preview {
	RecordSettingsView()
}
