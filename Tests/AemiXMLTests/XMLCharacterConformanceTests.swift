import AemiXML
import Testing

@Suite
struct XMLCharacterConformanceTests {
    private static func drain(_ bytes: [UInt8]) throws(XMLError) -> [XMLEvent] {
        var reader = XMLReader(bytes)
        var events: [XMLEvent] = []
        while let event = try reader.next() { events.append(event) }
        return events
    }

    @Test func `XMLReader rejects invalid UTF-8 in raw text, attributes, comments, and CDATA`() {
        let cases: [[UInt8]] = [
            Array("<a/>".utf8) + [0xFF],
            Array("<a>".utf8) + [0xC0, 0xAF] + Array("</a>".utf8),  // overlong
            Array("<a>".utf8) + [0xED, 0xA0, 0x80] + Array("</a>".utf8),  // UTF-8 encoded surrogate
            Array("<a x=\"".utf8) + [0x80] + Array("\"/>".utf8),
            Array("<!--".utf8) + [0xFF] + Array("--><a/>".utf8),
            Array("<a><![CDATA[".utf8) + [0xFE] + Array("]]></a>".utf8)
        ]
        for bytes in cases {
            #expect(throws: XMLError.self) { _ = try Self.drain(bytes) }
        }
    }

    @Test func `XMLReader rejects XML 1.0 illegal C0 controls and U+FFFE/U+FFFF in raw bytes`() {
        let illegalBytes: [[UInt8]] = [
            [0x00],  // NUL
            [0x01],
            [0x08],
            [0x0B],  // VT
            [0x0C],  // FF
            [0x1F],
            [0xEF, 0xBF, 0xBE],  // U+FFFE
            [0xEF, 0xBF, 0xBF]  // U+FFFF
        ]
        for bad in illegalBytes {
            #expect(throws: XMLError.self) { _ = try Self.drain(Array("<a>".utf8) + bad + Array("</a>".utf8)) }
            #expect(throws: XMLError.self) { _ = try Self.drain(Array("<a x=\"".utf8) + bad + Array("\"/>".utf8)) }
            #expect(throws: XMLError.self) {
                _ = try Self.drain(Array("<a><![CDATA[".utf8) + bad + Array("]]></a>".utf8))
            }
            #expect(throws: XMLError.self) { _ = try Self.drain(Array("<!--".utf8) + bad + Array("--><a/>".utf8)) }
        }
    }

    @Test func `XMLReader accepts valid XML 1.0 characters including Tab, LF, CR, U+FFFD, and astral emoji`() throws {
        let valid = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><a>\t\r\nhello \u{FFFD} \u{1F600}</a>"
        let events = try Self.drain(Array(valid.utf8))
        #expect(!events.isEmpty)
    }

    @Test func `XMLReader rejects unsupported XML version declarations such as 1.1 or 2.0`() {
        for bad in [
            "<?xml version=\"1.1\"?><a/>",
            "<?xml version=\"2.0\"?><a/>"
        ] {
            #expect(throws: XMLError.self) { _ = try Self.drain(Array(bad.utf8)) }
        }
    }
}
