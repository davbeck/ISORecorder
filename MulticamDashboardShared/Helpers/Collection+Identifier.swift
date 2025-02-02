public extension Array where Element: Identifiable {
	subscript(id id: Element.ID) -> Element? {
		get {
			self.first(where: { $0.id == id })
		}
		set {
			if let newValue {
				if let index = self.firstIndex(where: { $0.id == newValue.id }) {
					self[index] = newValue
				} else {
					self.append(newValue)
				}
			} else if let index = self.firstIndex(where: { $0.id == id }) {
				self.remove(at: index)
			}
		}
	}
}
