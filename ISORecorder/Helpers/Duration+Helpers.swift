public extension Duration {
	var seconds: Double {
		Double(self.components.seconds) + Double(self.components.attoseconds) / 10e18
	}

	var milliseconds: Double {
		seconds * 1000
	}
}
