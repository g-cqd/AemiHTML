import AemiXML
import Testing

@Suite("XMLSerializer")
struct XMLSerializerTests {
    @Test("XMLSerializer round-trips SVG XMLTree cleanly with escaping")
    func roundTripSVG() throws {
        let src =
            "<svg viewBox=\"0 0 24 24\"><g transform=\"translate(2,4)\"><path d=\"M0 0L10 10\"/></g><title>A &amp; B</title></svg>"
        let parsed = try XMLTree(parsing: Array(src.utf8))
        let emitted = XMLSerializer.serialize(parsed)
        let reparsed = try XMLTree(parsing: Array(emitted.utf8))
        #expect(reparsed == parsed)
        #expect(emitted.contains("<path d=\"M0 0L10 10\"/>"))
        #expect(emitted.contains("A &amp; B"))
    }
}
