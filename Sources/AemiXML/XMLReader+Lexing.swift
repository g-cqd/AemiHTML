extension XMLReader {
    // MARK: Text

    mutating func readText() throws(XMLError) -> [UInt8] {
        let start = index
        let end = source[index...].firstIndex(of: UInt8(ascii: "<")) ?? source.count
        index = end
        return try decode(source[start ..< end], at: start, attribute: false)
    }

    /// `raw` with its references replaced and its line breaks normalized; in an attribute, tabs and line breaks also become
    /// spaces.
    func decode(_ raw: ArraySlice<UInt8>, at start: Int, attribute: Bool) throws(XMLError) -> [UInt8] {
        var text: [UInt8] = []
        text.reserveCapacity(raw.count)
        var position = raw.startIndex
        while position < raw.endIndex {
            let byte = raw[position]
            switch byte {
                case UInt8(ascii: "&"):
                    guard let semicolon = raw[position...].firstIndex(of: UInt8(ascii: ";")) else {
                        if options.lenient {
                            text.append(byte)
                            position += 1
                            continue
                        }
                        throw XMLError(.unterminated("reference"), at: position)
                    }
                    let refSlice = raw[(position + 1) ..< semicolon]
                    if options.lenient {
                        if !Self.tryAppendReference(refSlice, to: &text) {
                            text.append(contentsOf: raw[position ... semicolon])
                        }
                    } else {
                        try Self.appendReference(refSlice, to: &text, at: position)
                    }
                    position = semicolon + 1
                    continue
                case 0x0D:
                    text.append(attribute ? 0x20 : 0x0A)
                    if position + 1 < raw.endIndex, raw[position + 1] == 0x0A { position += 1 }
                case 0x0A, 0x09:
                    text.append(attribute ? 0x20 : byte)
                case UInt8(ascii: ">")
                where !options.lenient && !attribute && position >= raw.startIndex + 2
                    && raw[position - 2] == UInt8(ascii: "]") && raw[position - 1] == UInt8(ascii: "]"):
                    throw XMLError(.expected("no ]]> in text"), at: position - 2)
                default:
                    text.append(byte)
            }
            position += 1
        }
        return text
    }

    static func appendReference(_ name: ArraySlice<UInt8>, to text: inout [UInt8], at offset: Int)
        throws(XMLError)
    {
        if !tryAppendReference(name, to: &text) {
            throw XMLError(.undefinedEntity(String(decoding: name, as: UTF8.self)), at: offset)
        }
    }

    @discardableResult
    static func tryAppendReference(_ name: ArraySlice<UInt8>, to text: inout [UInt8]) -> Bool {
        switch String(decoding: name, as: UTF8.self) {
            case "lt": text.append(UInt8(ascii: "<"))
            case "gt": text.append(UInt8(ascii: ">"))
            case "amp": text.append(UInt8(ascii: "&"))
            case "apos": text.append(UInt8(ascii: "'"))
            case "quot": text.append(UInt8(ascii: "\""))
            default:
                guard name.first == UInt8(ascii: "#"), let scalar = characterReference(name.dropFirst()) else {
                    return false
                }
                text.append(contentsOf: String(Character(scalar)).utf8)
        }
        return true
    }

    /// The character `&#…;` names, when it is one XML allows.
    static func characterReference(_ digits: ArraySlice<UInt8>) -> Unicode.Scalar? {
        let hex = digits.first == UInt8(ascii: "x")
        let body = hex ? digits.dropFirst() : digits
        guard !body.isEmpty, body.count <= 8,
            let value = UInt32(String(decoding: body, as: UTF8.self), radix: hex ? 16 : 10)
        else { return nil }
        let allowed =
            value == 0x9 || value == 0xA || value == 0xD || (0x20 ... 0xD7FF).contains(value)
            || (0xE000 ... 0xFFFD).contains(value) || (0x10000 ... 0x10FFFF).contains(value)
        return allowed ? Unicode.Scalar(value) : nil
    }

    // MARK: Lexing

    mutating func readName() throws(XMLError) -> ArraySlice<UInt8> {
        let start = index
        guard index < source.count, Self.isNameStart(source[index]) else {
            throw XMLError(.expected("a name"), at: index)
        }
        index += 1
        while index < source.count, Self.isNameStart(source[index]) || Self.isNameByte(source[index]) { index += 1 }
        return source[start ..< index]
    }

    /// Skips white space, then `byte`.
    mutating func expect(_ byte: UInt8) throws(XMLError) {
        skipSpaces()
        guard index < source.count, source[index] == byte else {
            throw XMLError(.expected(String(Unicode.Scalar(byte))), at: index)
        }
        index += 1
    }

    @discardableResult
    mutating func skipSpaces() -> Bool {
        let start = index
        while index < source.count, Self.isSpace(source[index]) { index += 1 }
        return index > start
    }

    func matches(_ literal: String) -> Bool { source[index...].starts(with: literal.utf8) }

    func find(_ literal: String) -> Int? {
        let bytes = Array(literal.utf8)
        var from = index
        while let at = source[from...].firstIndex(of: bytes[0]) {
            guard at + bytes.count <= source.count else { return nil }
            if source[at ..< at + bytes.count].elementsEqual(bytes) { return at }
            from = at + 1
        }
        return nil
    }

    /// The value of `name="…"` in an XML declaration.
    static func pseudoAttribute(_ name: String, in data: ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        let key = Array(name.utf8)
        guard let at = data.indices.first(where: { data[$0...].starts(with: key) }) else { return nil }
        guard
            let quote = data[(at + key.count)...]
                .firstIndex(where: { $0 == UInt8(ascii: "\"") || $0 == UInt8(ascii: "'") }),
            let end = data[(quote + 1)...].firstIndex(of: data[quote])
        else { return nil }
        return data[(quote + 1) ..< end]
    }

    static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }

    /// A byte a name may start with: a letter, `_`, `:`, or any byte of a character outside ASCII.
    static func isNameStart(_ byte: UInt8) -> Bool {
        (byte | 0x20) >= UInt8(ascii: "a") && (byte | 0x20) <= UInt8(ascii: "z") || byte == UInt8(ascii: "_")
            || byte == UInt8(ascii: ":") || byte >= 0x80
    }

    static func isNameByte(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
            || byte == UInt8(ascii: ".")
    }

    static func normalizedLineBreaks(_ raw: ArraySlice<UInt8>) -> [UInt8] {
        guard raw.contains(0x0D) else { return Array(raw) }
        var text: [UInt8] = []
        text.reserveCapacity(raw.count)
        var position = raw.startIndex
        while position < raw.endIndex {
            if raw[position] == 0x0D {
                text.append(0x0A)
                if position + 1 < raw.endIndex, raw[position + 1] == 0x0A { position += 1 }
            } else {
                text.append(raw[position])
            }
            position += 1
        }
        return text
    }
}
