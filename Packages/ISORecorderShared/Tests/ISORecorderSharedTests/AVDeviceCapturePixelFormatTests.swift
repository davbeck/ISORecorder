import CoreMedia
import CoreVideo
import CustomDump
import Testing
@testable import ISORecorderShared

@Suite("AV device capture pixel format")
struct AVDeviceCapturePixelFormatTests {
	@Test(arguments: [
		kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
		kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
		kCVPixelFormatType_422YpCbCr8,
		kCVPixelFormatType_422YpCbCr8_yuvs,
		kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
		kCVPixelFormatType_422YpCbCr10,
		kCVPixelFormatType_32BGRA,
	])
	func preservesNativeRangeChromaBitDepthAndAlpha(_ nativeFormat: OSType) {
		let supportedFormats = [
			kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
			kCVPixelFormatType_422YpCbCr8,
			nativeFormat,
		]

		expectNoDifference(
			preferredCapturePixelFormat(nativeFormat: nativeFormat, supportedFormats: supportedFormats),
			nativeFormat,
		)
	}

	@Test(arguments: [OSType(0x6D6A_7067), kCMVideoCodecType_H264])
	func leavesCompressedNativeFormatsToAVFoundation(_ nativeFormat: OSType) {
		expectNoDifference(
			preferredCapturePixelFormat(
				nativeFormat: nativeFormat,
				supportedFormats: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr8],
			),
			nil,
		)
	}

	@Test(arguments: [
		kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
		kCVPixelFormatType_422YpCbCr8_yuvs,
		kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
		kCVPixelFormatType_422YpCbCr10,
		kCVPixelFormatType_32BGRA,
		OSType(0x7A7A_7A7A),
	])
	func doesNotSubstituteAnotherFormatWhenNativeIsUnsupported(_ nativeFormat: OSType) {
		expectNoDifference(
			preferredCapturePixelFormat(
				nativeFormat: nativeFormat,
				supportedFormats: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr8],
			),
			nil,
		)
	}

	@Test(arguments: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr8])
	func leavesOutputNegotiationToAVFoundationWhenNoFormatsAreAdvertised(_ nativeFormat: OSType) {
		expectNoDifference(
			preferredCapturePixelFormat(nativeFormat: nativeFormat, supportedFormats: []),
			nil,
		)
	}
}
