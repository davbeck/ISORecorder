import Accelerate
import CoreMedia
import CoreVideo
import Foundation

/// Converts packed 8-bit 4:2:2 to the encoder's NV12 input without GPU work.
/// A GPU recovery can otherwise fail AVAssetWriter's implicit pixel transfer
/// and leave an otherwise healthy recording unfinished.
final class RecordingVideoConverter {
	enum Error: Swift.Error {
		case coreVideo(operation: String, status: CVReturn)
		case coreMedia(operation: String, status: OSStatus)
		case vImage(operation: String, status: vImage_Error)
	}

	private let pool: CVPixelBufferPool
	private var chroma = vImage_Buffer()

	init(width: Int, height: Int) throws {
		var pool: CVPixelBufferPool?
		let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, [
			kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
			kCVPixelBufferWidthKey: width,
			kCVPixelBufferHeightKey: height,
			kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
		] as CFDictionary, &pool)
		guard status == kCVReturnSuccess, let pool else {
			throw Error.coreVideo(operation: "Creating video conversion pool", status: status)
		}
		self.pool = pool
		let imageStatus = vImageBuffer_Init(&chroma, vImagePixelCount(height), vImagePixelCount(width), 8, vImage_Flags(kvImageNoFlags))
		guard imageStatus == kvImageNoError else {
			throw Error.vImage(operation: "Allocating chroma storage", status: imageStatus)
		}
	}

	deinit {
		free(chroma.data)
	}

	func convert(_ sample: CMSampleBuffer) throws -> CMSampleBuffer {
		let source = sample.imageBuffer!
		var pixelBuffer: CVPixelBuffer?
		var status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
		guard status == kCVReturnSuccess, let pixelBuffer else {
			throw Error.coreVideo(operation: "Allocating converted video", status: status)
		}
		status = CVPixelBufferLockBaseAddress(source, .readOnly)
		guard status == kCVReturnSuccess else {
			throw Error.coreVideo(operation: "Reading packed video", status: status)
		}
		defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
		status = CVPixelBufferLockBaseAddress(pixelBuffer, [])
		guard status == kCVReturnSuccess else {
			throw Error.coreVideo(operation: "Writing converted video", status: status)
		}
		defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

		let width = CVPixelBufferGetWidth(source)
		let height = CVPixelBufferGetHeight(source)
		let base = CVPixelBufferGetBaseAddress(source)!
		var luma = vImage_Buffer(data: CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)!, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0))
		var sourceChannels: [UnsafeRawPointer?] = [UnsafeRawPointer(base.advanced(by: 1)), UnsafeRawPointer(base)]
		let imageStatus = withUnsafePointer(to: &luma) { luma in
			withUnsafePointer(to: &chroma) { chroma in
				var destinations: [UnsafePointer<vImage_Buffer>?] = [luma, chroma]
				return vImageConvert_ChunkyToPlanar8(&sourceChannels, &destinations, 2, 2, vImagePixelCount(width), vImagePixelCount(height), CVPixelBufferGetBytesPerRow(source), vImage_Flags(kvImageNoFlags))
			}
		}
		guard imageStatus == kvImageNoError else {
			throw Error.vImage(operation: "Separating packed video planes", status: imageStatus)
		}
		var sourceChroma = chroma
		sourceChroma.width /= 2
		var destinationChroma = vImage_Buffer(data: CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)!, height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)), width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)), rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1))
		let scaleStatus = vImageScale_CbCr8(&sourceChroma, &destinationChroma, nil, vImage_Flags(kvImageHighQualityResampling))
		guard scaleStatus == kvImageNoError else {
			throw Error.vImage(operation: "Subsampling video chroma", status: scaleStatus)
		}
		CVBufferPropagateAttachments(source, pixelBuffer)

		var format: CMVideoFormatDescription?
		var mediaStatus = CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
		guard mediaStatus == noErr, let format else {
			throw Error.coreMedia(operation: "Describing converted video", status: mediaStatus)
		}
		var timing = CMSampleTimingInfo(duration: sample.duration, presentationTimeStamp: sample.presentationTimeStamp, decodeTimeStamp: sample.decodeTimeStamp)
		var converted: CMSampleBuffer?
		mediaStatus = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &converted)
		guard mediaStatus == noErr, let converted else {
			throw Error.coreMedia(operation: "Creating converted video sample", status: mediaStatus)
		}
		return converted
	}
}
