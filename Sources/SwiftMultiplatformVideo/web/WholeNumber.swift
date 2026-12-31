/// `value` from the page as a whole number. An `Int` has 32 bits in a browser, and one that doesn't fit stops the app: a small
/// segment that came within a millisecond already counts more than 2 147 483 647 bits a second. So it is kept inside that.
public func wholeNumber(_ value: Double) -> Int {
    value.isNaN ? 0 : Int(min(max(value, Double(Int32.min)), Double(Int32.max)))
}
