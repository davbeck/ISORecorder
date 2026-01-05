extension Set {
	subscript(contains element: Element) -> Bool {
		get {
			self.contains(element)
		}
		set {
			if newValue {
				self.insert(element)
			} else {
				self.remove(element)
			}
		}
	}
}

extension Array where Element: Equatable {
	subscript(contains element: Element) -> Bool {
		get {
			self.contains(element)
		}
		set {
			if newValue {
				guard !self.contains(element) else { return }
				self.append(element)
			} else {
				self.removeAll(where: { $0 == element })
			}
		}
	}
}
