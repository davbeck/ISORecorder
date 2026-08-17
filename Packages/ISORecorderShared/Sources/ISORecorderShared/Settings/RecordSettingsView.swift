import Dependencies
import os
import Sharing
import SwiftUI
import UniformTypeIdentifiers

struct RecordSettingsView: View {
	@Shared(.configuration) private var configuration
	@Dependency(\.recordingVolumeController) private var recordingVolumeController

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

			Section("External Drive") {
				Toggle(
					"Mount recording drive when recording starts",
					isOn: Binding($configuration).automaticallyMountRecordingVolumeSetting,
				)
				.toggleStyle(.checkbox)
				.disabled(!isExternalRecordingDirectory)

				Toggle(
					"Unmount recording drive when recording stops",
					isOn: Binding($configuration).automaticallyUnmountRecordingVolume,
				)
				.toggleStyle(.checkbox)
				.disabled(!configuration.automaticallyMountRecordingVolume)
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
		.fileImporter(isPresented: $isFileImporterPresented, allowedContentTypes: [.folder]) {
			folderSelectionCompleted($0)
		}
	}

	private var isExternalRecordingDirectory: Bool {
		configuration.recordingDirectory.isMountedBelowVolumesDirectory
	}

	private func folderSelectionCompleted(_ result: Result<URL, any Error>) {
		switch result {
		case let .success(url):
			let information = recordingVolumeController.information(url)
			$configuration.withLock {
				$0.recordingDirectory = url
				$0.recordingVolumeRelativePath = information?.identity.relativePath
				$0.recordingVolumeName = information?.identity.name
				$0.recordingVolumeUUID = information?.identity.uuid
				$0.automaticallyMountRecordingVolume = information?.isExternal == true
				$0.automaticallyUnmountRecordingVolume = false
			}
		case let .failure(error):
			log.error("failed to import file", error)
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

private extension Configuration {
	var automaticallyMountRecordingVolumeSetting: Bool {
		get { automaticallyMountRecordingVolume }
		set {
			automaticallyMountRecordingVolume = newValue
			if !newValue {
				automaticallyUnmountRecordingVolume = false
			}
		}
	}
}

#Preview {
	RecordSettingsView()
}
