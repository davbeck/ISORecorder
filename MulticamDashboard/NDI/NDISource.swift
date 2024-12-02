struct NDISource: Hashable {
	var name: String
}

extension NDISource: Identifiable {
	var id: String { name }
}

extension NDISource {
	init?(_ source: NDIlib_source_t) {
		guard let p_ndi_name = source.p_ndi_name else {
			return nil
		}

		self.init(
			name: String(cString: p_ndi_name)
		)
	}
}
