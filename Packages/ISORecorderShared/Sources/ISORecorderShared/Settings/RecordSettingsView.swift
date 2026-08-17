import os
import Sharing
import SwiftUI
import UniformTypeIdentifiers

struct RecordSettingsView: View {
	@Shared(.configuration) private var configuration

	@State private var isFileImporterPresented: Bool = false
	@State private var isAutomaticDeletionConfirmationPresented = false

	var body: some View {
		Form {
			Section("Recording Folder") {
				HStack {
					Text("Record to")

					Spacer()

					Text(configuration.recordingDirectory.path(percentEncoded: false))
						.foregroundStyle(.secondary)
						.lineLimit(1)
						.truncationMode(.middle)

					Button("Choose Folder") {
						isFileImporterPresented = true
					}
				}
			}

			Section("Storage") {
				VStack(alignment: .leading, spacing: 4) {
					Toggle(
						"Delete old recordings when storage is low",
						isOn: automaticDeletionBinding,
					)
					.toggleStyle(.checkbox)

					Text("When less than 10% of the disk is free, up to 50 GB, ISORecorder permanently deletes the oldest days of recordings until enough space is available. Today’s recordings and recordings still in progress are never deleted.")
						.font(.callout)
						.foregroundStyle(.secondary)
						.padding(.leading, 20)
				}
			}
		}
		.padding()
		.alert(
			"Enable Automatic Deletion?",
			isPresented: $isAutomaticDeletionConfirmationPresented,
		) {
			Button("Cancel", role: .cancel) {}
			Button("Enable Automatic Deletion", role: .destructive) {
				$configuration.withLock {
					$0.automaticallyDeleteOldRecordings = true
				}
			}
		} message: {
			Text("ISORecorder will permanently delete the oldest recordings when storage is low. Recordings from today are always kept. This can’t be undone.")
		}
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

	private var automaticDeletionBinding: Binding<Bool> {
		Binding(
			get: { configuration.automaticallyDeleteOldRecordings },
			set: { isEnabled in
				if isEnabled {
					isAutomaticDeletionConfirmationPresented = true
				} else {
					$configuration.withLock {
						$0.automaticallyDeleteOldRecordings = false
					}
				}
			},
		)
	}
}

#Preview {
	RecordSettingsView()
}
