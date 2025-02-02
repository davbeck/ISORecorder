import CoreGraphics
import CoreImage
import Dependencies
import DependenciesAdditions

final class NDIReceiver: @unchecked Sendable {
	@ObservationIgnored
	@Dependency(\.logger) private var logger
	
	let ndi: NDI

	let pNDI_recv: NDIlib_recv_instance_t

	convenience init?() {
		guard let ndi = NDI.shared else {
			return nil
		}

		self.init(ndi: ndi)
	}

	init(ndi: NDI) {
		self.ndi = ndi

		var recv_desc = NDIlib_recv_create_v3_t(
			.init(nil, nil),
			NDIlib_recv_color_format_UYVY_BGRA,
			NDIlib_recv_bandwidth_highest,
			true,
			nil
		)
		pNDI_recv = NDIlib_recv_create_v3(&recv_desc)
	}

	deinit {
		NDIlib_recv_destroy(pNDI_recv)
	}

	func connect(name: String) async {
		guard let find = NDIFind(ndi: self.ndi) else { return }
		guard let source = await find.getSource(named: name) else { return }

		self.connect(source)
	}

	func connect(_ source: NDISource) {
		var sourceRef = source.ref

		NDIlib_recv_connect(pNDI_recv, &sourceRef)
	}

	func capture() -> NDIFrame {
		// The descriptors
		var video_frame: NDIlib_video_frame_v2_t = .init(0, 0, .init(0), 0, 0, 0, .init(0), 0, nil, 0, nil, 0)
		var audio_frame: NDIlib_audio_frame_v3_t = .init(0, 0, 0, 0, NDIlib_FourCC_audio_type_FLTP, nil, 0, nil, 0)
		var metadata_frame: NDIlib_metadata_frame_t = .init(0, 0, nil)

		let frameType = NDIlib_recv_capture_v3(
			pNDI_recv,
			&video_frame,
			&audio_frame,
			&metadata_frame,
			0
		)
		
		switch frameType {
		// No data
		case NDIlib_frame_type_none:
//			print("No data received.")
			return .none
		case NDIlib_frame_type_video:
			let videoFrame = NDIVideoFrame(video_frame, receiver: self)

			return .video(videoFrame)
		case NDIlib_frame_type_audio:
			logger.debug("Audio data received (\(audio_frame.no_samples) samples).")
			NDIlib_recv_free_audio_v3(pNDI_recv, &audio_frame)

			return .audio
		case NDIlib_frame_type_metadata:
			logger.debug("NDIlib_frame_type_metadata")
			NDIlib_recv_free_metadata(pNDI_recv, &metadata_frame)

			return .metadata
		case NDIlib_frame_type_status_change:
			logger.debug("Status changed")

			return .statusChange
		default:
			logger.debug("Other \(frameType.rawValue)")

			return .unknown
		}
	}
}



enum NDIFrame {
	case none
	case video(NDIVideoFrame)
	case audio
	case metadata
	case statusChange
	case unknown
}
