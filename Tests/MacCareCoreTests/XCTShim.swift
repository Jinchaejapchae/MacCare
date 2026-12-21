import Testing

func XCTAssertEqual<T: Equatable>(_ a: T, _ b: T, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(a == b, sourceLocation: sourceLocation)
}
func XCTAssertEqualAcc<T: FloatingPoint>(_ a: T, _ b: T, accuracy: T, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(abs(a - b) <= accuracy, sourceLocation: sourceLocation)
}
func XCTAssertTrue(_ c: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(c, sourceLocation: sourceLocation)
}
func XCTAssertFalse(_ c: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(!c, sourceLocation: sourceLocation)
}
