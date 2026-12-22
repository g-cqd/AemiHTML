internal import AemiKernel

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
        /// entity it declares is still an error unless ``lenient`` is also enabled.
        public var skipsDoctype: Bool
        /// Automatically transcode single-byte legacy encodings declared in the XML prolog (`ISO-8859-1`,
        /// `ISO-8859-15`, `Windows-1252`, `US-ASCII`) to UTF-8.
        public var transcodesLegacyEncodings: Bool
        /// Lenient recovery mode for real-world government/open-data XML feeds: implies
        /// ``transcodesLegacyEncodings`` and ``skipsDoctype``, sanitizes illegal control or stray non-UTF-8 bytes,
        /// preserves bare `&` and undefined entities as literal text, accepts duplicate or unquoted attributes, and
        /// recovers from mismatched/unclosed tags.
        public var lenient: Bool

        /// Preset tuned for messy real-world XML feeds (such as ISO-8859-1 government open data).
        public static let lenient = Options(
            skipsDoctype: true,
            transcodesLegacyEncodings: true,
            lenient: true
        )

        public init(
            maximumDepth: Int = 256,
            maximumAttributes: Int = 256,
            skipsDoctype: Bool = false,
            transcodesLegacyEncodings: Bool = false,
            lenient: Bool = false
        ) {
            self.maximumDepth = maximumDepth
            self.maximumAttributes = maximumAttributes
            self.skipsDoctype = skipsDoctype
            self.transcodesLegacyEncodings = transcodesLegacyEncodings
            self.lenient = lenient
        }
    }

    public let source: [UInt8]
    public let options: Options
    var index: Int
    /// The names of the open elements, innermost last.
    var open: [ArraySlice<UInt8>] = []
    var sawRoot = false
    var validatedSource = false
    /// End-element names queued to emit before reading further markup (empty tags or lenient auto-closing).
    var pendingEnds: [ArraySlice<UInt8>] = []

    /// A reader of `source`; a UTF-8 byte-order mark is skipped.
    public init(_ source: [UInt8], options: Options = Options()) {
        self.options = options
        let bomStart = source.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        if options.transcodesLegacyEncodings || options.lenient,
            let legacy = XMLEncoding.declaredLegacyEncoding(in: source, startIndex: bomStart)
        {
            self.source = XMLEncoding.transcodeToUTF8(
                source,
                from: legacy,
                stripIllegalControls: options.lenient
            )
            self.index = bomStart
        } else if options.lenient {
            self.source = XMLEncoding.sanitizeLenientUTF8(source, startIndex: bomStart)
            self.index = bomStart
        } else {
            self.source = source
            self.index = bomStart
        }
    }

    /// The next event, or nil at the end of a well-formed document.
    public mutating func next() throws(XMLError) -> XMLEvent? {
        if !validatedSource {
            validatedSource = true
            if !options.lenient {
                try validateXML10Source()
            }
        }
        if !pendingEnds.isEmpty {
            let name = pendingEnds.removeFirst()
            return try close(name)
        }
        while index < source.count {
            if source[index] != UInt8(ascii: "<") {
                let start = index
                let text = try readText()
                guard !open.isEmpty else {
                    if !options.lenient {
                        guard text.allSatisfy(Self.isSpace) else { throw XMLError(.textOutsideRoot, at: start) }
                    }
                    continue
                }
                return .text(text)
            }
            if let event = try readMarkup() { return event }
        }
        if options.lenient, !open.isEmpty {
            let name = open[open.count - 1]
            return try close(name)
        }
        guard sawRoot || options.lenient else { throw XMLError(.noRoot, at: index) }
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
            guard options.skipsDoctype || options.lenient, !sawRoot || options.lenient else {
                throw XMLError(.doctypeNotAllowed, at: start)
            }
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
        guard open.isEmpty ? (!sawRoot || options.lenient) : true else { throw XMLError(.secondRoot, at: start) }
        guard open.count < options.maximumDepth else { throw XMLError(.tooDeep(options.maximumDepth), at: start) }
        var attributes: [XMLAttribute] = []
        while true {
            let spaced = skipSpaces()
            guard index < source.count else {
                if options.lenient { break }
                throw XMLError(.unterminated("start tag"), at: start)
            }
            if source[index] == UInt8(ascii: ">") {
                index += 1
                break
            }
            if matches("/>") {
                index += 2
                pendingEnds.append(name)
                break
            }
            guard spaced || options.lenient else {
                throw XMLError(.expected("white space between attributes"), at: index)
            }
            let attribute = try readAttribute()
            if let existingIdx = attributes.firstIndex(where: { $0.name == attribute.name }) {
                if options.lenient {
                    attributes[existingIdx] = attribute
                    continue
                }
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
        guard index < source.count else {
            throw XMLError(.expected("a quoted attribute value"), at: index)
        }
        if source[index] != UInt8(ascii: "\"") && source[index] != UInt8(ascii: "'") {
            guard options.lenient else {
                throw XMLError(.expected("a quoted attribute value"), at: index)
            }
            let start = index
            while index < source.count,
                !Self.isSpace(source[index]),
                source[index] != UInt8(ascii: ">"),
                !(source[index] == UInt8(ascii: "/") && index + 1 < source.count
                    && source[index + 1] == UInt8(ascii: ">"))
            {
                index += 1
            }
            return XMLAttribute(name: name, value: try decode(source[start ..< index], at: start, attribute: true))
        }
        let quote = source[index]
        index += 1
        let start = index
        guard let end = source[index...].firstIndex(of: quote) else {
            throw XMLError(.unterminated("attribute value"), at: start)
        }
        if !options.lenient, let lessThan = source[start ..< end].firstIndex(of: UInt8(ascii: "<")) {
            throw XMLError(.expected("no < in an attribute value"), at: lessThan)
        }
        index = end + 1
        return XMLAttribute(name: name, value: try decode(source[start ..< end], at: start, attribute: true))
    }

    private mutating func readEndTag() throws(XMLError) -> XMLEvent? {
        let start = index
        index += 2
        let name = try readName()
        try expect(UInt8(ascii: ">"))
        if let innermost = open.last, innermost == name {
            return try close(name)
        }
        guard options.lenient else {
            throw XMLError(.mismatchedEndTag(String(decoding: name, as: UTF8.self)), at: start)
        }
        // Lenient recovery: if an ancestor matches, queue intermediate closes; otherwise ignore stray end tag.
        guard let matchIdx = open.lastIndex(where: { $0 == name }) else {
            return nil
        }
        let toClose = open[matchIdx...].reversed()
        var iterator = toClose.makeIterator()
        guard let first = iterator.next() else { return nil }
        while let nextName = iterator.next() {
            pendingEnds.append(nextName)
        }
        return try close(first)
    }

    private mutating func close(_ name: ArraySlice<UInt8>) throws(XMLError) -> XMLEvent {
        open.removeLast()
        return .endElement(name: name)
    }

    private mutating func readComment() throws(XMLError) -> XMLEvent {
        let start = index
        index += 4
        if options.lenient {
            guard let end = find("-->") else { throw XMLError(.unterminated("comment"), at: start) }
            let text = source[index ..< end]
            index = end + 3
            return .comment(text)
        }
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
        guard
            options.lenient
                || ((start == 0 || (start == 3 && source.starts(with: [0xEF, 0xBB, 0xBF])))
                    && target.elementsEqual("xml".utf8))
        else {
            throw XMLError(.misplacedDeclaration, at: start)
        }
        if let version = Self.pseudoAttribute("version", in: data), !options.lenient {
            guard version.elementsEqual("1.0".utf8) else {
                throw XMLError(.expected("XML version 1.0"), at: start)
            }
        }
        if let encoding = Self.pseudoAttribute("encoding", in: data) {
            let name = encoding.map { $0 | 0x20 }
            let isUTF8 = name.elementsEqual("utf-8".utf8) || name.elementsEqual("utf8".utf8)
            let isAllowedLegacy =
                (options.transcodesLegacyEncodings || options.lenient)
                && XMLEncoding.legacyEncoding(named: encoding) != nil
            guard isUTF8 || isAllowedLegacy else {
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

extension XMLReader {
    /// Validates the entire raw source once for UTF-8 well-formedness and XML 1.0 (5th ed.) §2.2 `Char`
    /// (`#x9 | #xA | #xD | [#x20-#xD7FF] | [#xE000-#xFFFD] | [#x10000-#x10FFFF]`).
    private func validateXML10Source() throws(XMLError) {
        try source.withUnsafeBufferPointer { buf throws(XMLError) in
            guard let p = buf.baseAddress else { return }
            let n = buf.count
            var j = index
            while j < n {
                let b = unsafe p[j]
                if b < 0x80 {
                    if b < 0x20, b != 0x09, b != 0x0A, b != 0x0D {
                        throw XMLError(.expected("legal XML 1.0 character"), at: j)
                    }
                    j &+= 1
                } else {
                    guard let length = unsafe UTF8Validation.sequenceLength(p, j, n) else {
                        throw XMLError(.expected("valid UTF-8"), at: j)
                    }
                    // XML 1.0 §2.2 forbids U+FFFE (EF BF BE) and U+FFFF (EF BF BF); surrogates are
                    // already rejected by `UTF8Validation.sequenceLength`.
                    if length == 3, unsafe p[j] == 0xEF, unsafe p[j &+ 1] == 0xBF, unsafe p[j &+ 2] >= 0xBE {
                        throw XMLError(.expected("legal XML 1.0 character"), at: j)
                    }
                    j &+= length
                }
            }
        }
    }
}
