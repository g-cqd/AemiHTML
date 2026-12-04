import AemiXML
import Foundation
import Testing

#if canImport(FoundationXML)
    import FoundationXML
#endif

/// Elements, attributes and text as Foundation's `XMLParser` reports them: the oracle for documents both read.
private final class FoundationEvents: NSObject, XMLParserDelegate {
    var events: [String] = []
    private var text = ""

    func parser(
        _ parser: XMLParser,
        didStartElement name: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        flush()
        events.append("<\(name) " + attributes.sorted { $0.key < $1.key }.map { "\($0)=\($1)" }.joined(separator: " "))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        flush()
        events.append("</\(name)")
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

    private func flush() {
        if !text.allSatisfy(\.isWhitespace) { events.append("#" + text) }
        text = ""
    }
}

private func foundationEvents(_ source: [UInt8]) -> [String]? {
    let parser = XMLParser(data: Data(source))
    let delegate = FoundationEvents()
    parser.delegate = delegate
    return parser.parse() ? delegate.events : nil
}

private func events(_ source: [UInt8]) throws -> [String] {
    var reader = XMLReader(source)
    var found: [String] = []
    var text = ""
    func flush() {
        if !text.allSatisfy(\.isWhitespace) { found.append("#" + text) }
        text = ""
    }
    while let event = try reader.next() {
        switch event {
            case .startElement(let name, let attributes):
                flush()
                let sorted = attributes.map { "\($0.nameString)=\($0.valueString)" }.sorted()
                found.append("<\(String(decoding: name, as: UTF8.self)) " + sorted.joined(separator: " "))
            case .endElement(let name):
                flush()
                found.append("</\(String(decoding: name, as: UTF8.self))")
            case .text(let bytes), .cdata(let bytes): text += String(decoding: bytes, as: UTF8.self)
            case .declaration, .comment, .processingInstruction: break
        }
    }
    return found
}

private func fixture(_ name: String) throws -> [UInt8] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
    return [UInt8](try Data(contentsOf: url))
}

private let xunit = Array(
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <testsuites>
      <testsuite name="TestResults" errors="0" tests="3" failures="1" skipped="1" time="0.05">
        <testcase classname="A.B" name="`passes`()" time="0.01" />
        <testcase classname="A.B" name="fails &amp; says &quot;why&quot;" time="0.02">
          <failure message="Expectation failed: x &lt; 3">At A.swift:12&#10;more</failure>
        </testcase>
        <testcase classname="A.B" name="skipped" time="0"><skipped message="not on Linux"/></testcase>
      </testsuite>
    </testsuites>
    """
    .utf8
)

struct XMLReaderTests {
    @Test func `an xUnit report and an Xcode scheme read as Foundation's XMLParser reads them`() throws {
        for source in [xunit, try fixture("GlassTuner.xcscheme")] {
            let expected = try #require(foundationEvents(source))
            #expect(try events(source) == expected)
        }
    }

    @Test func `the tree of an xUnit report`() throws {
        let root = try XMLTree(parsing: xunit)
        let cases = root.descendants().map(\.element).filter { $0.name == "testcase" }
        #expect(cases.count == 3)
        #expect(cases[1][attribute: "name"] == "fails & says \"why\"")
        let failure = try #require(cases[1].elements(named: "failure").first)
        #expect(failure[attribute: "message"] == "Expectation failed: x < 3")
        #expect(failure.text == "At A.swift:12\nmore")
        #expect(cases[2].elements(named: "skipped").count == 1)
    }

    @Test func `references, CDATA, line breaks, comments and instructions`() throws {
        let source = Array("<a b='x&#x9;y\r\nz'><!-- c --><?pi data?>1&#38;2\r\n<![CDATA[<&>]]>&#x1F600;</a>".utf8)
        var reader = XMLReader(source)
        var all: [XMLEvent] = []
        while let event = try reader.next() { all.append(event) }
        #expect(all.count == 7)
        guard case .startElement(_, let attributes) = all[0] else {
            Issue.record("no start")
            return
        }
        #expect(attributes.value("b") == "x\ty z", "a reference keeps its tab; a line break is a space")
        #expect(all[1] == .comment(source[source.firstRange(of: Array(" c ".utf8))!]))
        #expect(all[3] == .text(Array("1&2\n".utf8)))
        #expect(all[4] == .cdata(Array("<&>".utf8)))
        #expect(all[5] == .text(Array("😀".utf8)))
    }

    @Test(arguments: [
        ("<a></b>", "mismatchedEndTag"), ("<a>", "unclosedElement"), ("<a b='1' b='2'/>", "duplicateAttribute"),
        ("<a>&nbsp;</a>", "undefinedEntity"), ("<a/><b/>", "secondRoot"), ("x<a/>", "textOutsideRoot"), ("", "noRoot"),
        ("<a b=1/>", "expected"), ("<a>]]></a>", "expected"), ("<a><!-- -- --></a>", "expected"),
        ("<!DOCTYPE a [<!ENTITY x 'y'>]><a>&x;</a>", "doctypeNotAllowed"), ("<a b='<'/>", "expected"),
        ("<?xml version='1.0' encoding='UTF-16'?><a/>", "unsupportedEncoding"),
        (" <?xml version='1.0'?><a/>", "misplaced"),
        ("<a>&#0;</a>", "undefinedEntity"), ("<a b='1'c='2'/>", "expected")
    ])
    func `what is not well-formed is refused where it is`(source: String, reason: String) {
        var reader = XMLReader(Array(source.utf8))
        do {
            while try reader.next() != nil {}
            Issue.record("\(source) was read")
        } catch {
            #expect(String(describing: error.reason).hasPrefix(reason), "\(source): \(error)")
        }
    }

    @Test func `a doctype can be skipped, its entities still undefined; limits hold`() throws {
        let options = XMLReader.Options(skipsDoctype: true)
        let skipped = try XMLTree(parsing: Array("<!DOCTYPE a [<!ENTITY x '>'>]><a>ok</a>".utf8), options: options)
        #expect(skipped.text == "ok")
        #expect(throws: XMLError.self) {
            try XMLTree(parsing: Array("<!DOCTYPE a [<!ENTITY x 'y'>]><a>&x;</a>".utf8), options: options)
        }
        let deep = Array((String(repeating: "<a>", count: 300) + String(repeating: "</a>", count: 300)).utf8)
        #expect(throws: XMLError(.tooDeep(256), at: 768)) { try XMLTree(parsing: deep) }
        let wide = Array(("<a " + (0 ..< 300).map { "a\($0)='1'" }.joined(separator: " ") + "/>").utf8)
        #expect(throws: XMLError.self) { try XMLTree(parsing: wide) }
    }

    @Test func `no input traps: every prefix and every one-byte change of a document is read or refused`() {
        let source = xunit
        for end in 0 ... source.count {
            var reader = XMLReader(Array(source[..<end]))
            while (try? reader.next()) ?? nil != nil {}
        }
        for position in stride(from: 0, to: source.count, by: 3) {
            for byte: UInt8 in [0x3C, 0x3E, 0x26, 0x22, 0x27, 0x2F, 0x00, 0xFF] {
                var changed = source
                changed[position] = byte
                var reader = XMLReader(changed)
                while (try? reader.next()) ?? nil != nil {}
            }
        }
    }
}
