import Foundation
import Testing
@testable import ISORecorderShared

@Suite("Configuration.ProPresenter")
struct ProPresenterConfigurationTests {
	@Test func urlConstruction() {
		var pp = Configuration.ProPresenter()
		pp.host = " 192.168.1.100 "
		pp.port = 8080
		pp.enabled = true

		let url = pp.url
		#expect(url?.absoluteString == "http://192.168.1.100:8080")
	}

	@Test func urlReturnsNilWhenDisabled() {
		var pp = Configuration.ProPresenter()
		pp.enabled = false

		#expect(pp.url == nil)
	}

	@Test(arguments: [0, -1, 65_536])
	func urlReturnsNilForInvalidPort(port: Int) {
		var pp = Configuration.ProPresenter()
		pp.port = port

		#expect(pp.url == nil)
	}

	@Test func urlReturnsNilForEmptyHost() {
		var pp = Configuration.ProPresenter()
		pp.host = "  \n "

		#expect(pp.url == nil)
	}

	@Test func defaultValues() {
		let pp = Configuration.ProPresenter()

		#expect(pp.host == "localhost")
		#expect(pp.port == 50001)
		#expect(pp.enabled == true)
		#expect(pp.chopOnItem == true)
		#expect(pp.startAndStopOnCapture == false)
	}
}
