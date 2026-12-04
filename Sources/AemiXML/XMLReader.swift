/// A pull reader of XML 1.0 in UTF-8: each call to ``next()`` returns the next event of a well-formed document, or throws
/// at the first place it is not.
///
/// What it reads: elements and attributes, text and CDATA sections (line breaks normalized to LF, attribute white space to
/// spaces), comments, processing instructions, the XML declaration, the five predefined entities and character references.
/// Namespace prefixes are kept as written (`a:b`).
///
/// What it refuses, by design: a document type declaration (DTD) by default, so no entity is ever declared, expanded or
/// fetched (XXE and entity-expansion attacks have nothing to work with); ``Options/skipsDoctype`` skips one without reading
/// its declarations. An encoding other than UTF-8, a reference to any other entity, more nesting than
/// ``Options/maximumDepth`` and more attributes on an element than ``Options/maximumAttributes``.
public struct XMLReader: Sendable {
    public struct Options: Sendable, Hashable {
        /// The deepest nesting of elements read.
        public var maximumDepth: Int
        /// The most attributes an element may have.
        public var maximumAttributes: Int
        /// Skip a document type declaration instead of refusing it. Its declarations are not read: a reference to an
        /// entity it declares is still an error.
        public var skipsDoctype: Bool

        public init(maximumDepth: Int = 256, maximumAttributes: Int = 256, skipsDoctype: Bool = false) {
            self.maximumDepth = maximumDepth
            self.maximumAttributes = maximumAttributes
            self.skipsDoctype = skipsDoctype
        }
    }

    public let source: [UInt8]
    public let options: Options
    var index: Int
    /// The names of the open elements, innermost last.
    var open: [ArraySlice<UInt8>] = []
    var sawRoot = false
    /// The end of an empty-element tag just read, owed before the next event.
    var pendingEnd: ArraySlice<UInt8>?

    /// A reader of `source`; a UTF-8 byte-order mark is skipped.
    public init(_ source: [UInt8], options: Options = Options()) {
        self.source = source
        self.options = options
        index = source.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    }

    /// The next event, or nil at the end of a well-formed document.
    public mutating func next() throws(XMLError) -> XMLEvent? {
        if let name = pendingEnd {
            pendingEnd = nil
            return try close(name)
        }
        while index < source.count {
            if source[index] != UInt8(ascii: "<") {
                let start = index
                let text = try readText()
                guard !open.isEmpty else {
                    guard text.allSatisfy(Self.isSpace) else { throw XMLError(.textOutsideRoot, at: start) }
                    continue
                }
                return .text(text)
            }
            if let event = try readMarkup() { return event }
        }
        guard sawRoot else { throw XMLError(.noRoot, at: index) }
        guard open.isEmpty else {
            throw XMLError(.unclosedElement(String(decoding: open.last ?? [], as: UTF8.self)), at: index)
        }
        return nil
    }

    // MARK: Markup

    /// Reads what starts at `<`: nil for what yields no event (a skipped doctype).
    private mutating func readMarkup() throws(XMLError) -> XMLEvent? {
        let start = index
        if matches("<?") { return try readProcessingInstruction() }
        if matches("<!--") { return try readComment() }
        if matches("<![CDATA[") {
            guard !open.isEmpty else { throw XMLError(.textOutsideRoot, at: start) }
            index += 9
            guard let end = find("]]>") else { throw XMLError(.unterminated("CDATA section"), at: start) }
            let text = Self.normalizedLineBreaks(source[index ..< end])
            index = end + 3
            return .cdata(text)
        }
        if matches("<!DOCTYPE") {
            guard options.skipsDoctype, !sawRoot else { throw XMLError(.doctypeNotAllowed, at: start) }
            try skipDoctype()
            return nil
        }
        if matches("</") { return try readEndTag() }
        return try readStartTag()
    }

    private mutating func readStartTag() throws(XMLError) -> XMLEvent {
        let start = index
        index += 1
        let name = try readName()
        guard open.isEmpty ? !sawRoot : true else { throw XMLError(.secondRoot, at: start) }
        guard open.count < options.maximumDepth else { throw XMLError(.tooDeep(options.maximumDepth), at: start) }
        var attributes: [XMLAttribute] = []
        while true {
            let spaced = skipSpaces()
            guard index < source.count else { throw XMLError(.unterminated("start tag"), at: start) }
            if source[index] == UInt8(ascii: ">") {
                index += 1
                break
            }
            if matches("/>") {
                index += 2
                pendingEnd = name
                break
            }
            guard spaced else { throw XMLError(.expected("white space between attributes"), at: index) }
            let attribute = try readAttribute()
            guard !attributes.contains(where: { $0.name == attribute.name }) else {
                throw XMLError(.duplicateAttribute(String(decoding: attribute.name, as: UTF8.self)), at: index)
            }
            guard attributes.count < options.maximumAttributes else {
                throw XMLError(.tooManyAttributes(options.maximumAttributes), at: index)
            }
            attributes.append(attribute)
        }
        sawRoot = true
        open.append(name)
        return .startElement(name: name, attributes: attributes)
    }

    private mutating func readAttribute() throws(XMLError) -> XMLAttribute {
        let name = try readName()
        try expect(UInt8(ascii: "="))
        skipSpaces()
        guard index < source.count, source[index] == UInt8(ascii: "\"") || source[index] == UInt8(ascii: "'") else {
            throw XMLError(.expected("a quoted attribute value"), at: index)
        }
        let quote = source[index]
        index += 1
        let start = index
        guard let end = source[index...].firstIndex(of: quote) else {
            throw XMLError(.unterminated("attribute value"), at: start)
        }
        if let lessThan = source[start ..< end].firstIndex(of: UInt8(ascii: "<")) {
            throw XMLError(.expected("no < in an attribute value"), at: lessThan)
        }
        index = end + 1
        return XMLAttribute(name: name, value: try decode(source[start ..< end], at: start, attribute: true))
    }

    private mutating func readEndTag() throws(XMLError) -> XMLEvent {
        let start = index
        index += 2
        let name = try readName()
        try expect(UInt8(ascii: ">"))
        guard let innermost = open.last, innermost == name else {
            throw XMLError(.mismatchedEndTag(String(decoding: name, as: UTF8.self)), at: start)
        }
        return try close(name)
    }

    private mutating func close(_ name: ArraySlice<UInt8>) throws(XMLError) -> XMLEvent {
        open.removeLast()
        return .endElement(name: name)
    }

    private mutating func readComment() throws(XMLError) -> XMLEvent {
        let start = index
        index += 4
        guard let end = find("--") else { throw XMLError(.unterminated("comment"), at: start) }
        guard end + 2 < source.count, source[end + 2] == UInt8(ascii: ">") else {
            throw XMLError(.expected("no -- inside a comment"), at: end)
        }
        let text = source[index ..< end]
        index = end + 3
        return .comment(text)
    }

    private mutating func readProcessingInstruction() throws(XMLError) -> XMLEvent? {
        let start = index
        index += 2
        let target = try readName()
        guard let end = find("?>") else { throw XMLError(.unterminated("processing instruction"), at: start) }
        let data = source[index ..< end].drop(while: Self.isSpace)
        index = end + 2
        guard target.count == 3, target.map({ $0 | 0x20 }).elementsEqual("xml".utf8) else {
            return .processingInstruction(target: target, data: data)
        }
        guard start == 0 || (start == 3 && source.starts(with: [0xEF, 0xBB, 0xBF])), target.elementsEqual("xml".utf8)
        else {
            throw XMLError(.misplacedDeclaration, at: start)
        }
        if let encoding = Self.pseudoAttribute("encoding", in: data) {
            let name = encoding.map { $0 | 0x20 }
            guard name.elementsEqual("utf-8".utf8) || name.elementsEqual("utf8".utf8) else {
                throw XMLError(.unsupportedEncoding(String(decoding: encoding, as: UTF8.self)), at: start)
            }
        }
        return .declaration(data)
    }

    /// Skips `<!DOCTYPE … >`, with an internal subset in brackets, without reading what it declares.
    private mutating func skipDoctype() throws(XMLError) {
        let start = index
        var depth = 0
        var quote: UInt8?
        while index < source.count {
            let byte = source[index]
            index += 1
            if let open = quote {
                if byte == open { quote = nil }
                continue
            }
            switch byte {
                case UInt8(ascii: "\""), UInt8(ascii: "'"): quote = byte
                case UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "]"): depth -= 1
                case UInt8(ascii: ">") where depth == 0: return
                default: break
            }
        }
        throw XMLError(.unterminated("document type declaration"), at: start)
    }
}
