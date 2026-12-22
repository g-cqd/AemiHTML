internal import AemiKernel

/// Legacy single-byte encoding detection and UTF-8 sanitization for ``XMLReader``.
enum XMLEncoding {
    enum LegacyEncoding: Sendable, Equatable {
        case iso8859_1
        case iso8859_15
        case windows1252
        case ascii
    }

    /// Maps an XML declaration `encoding` attribute value (case-insensitive) to a supported legacy single-byte encoding.
    static func legacyEncoding(named raw: ArraySlice<UInt8>) -> LegacyEncoding? {
        var lower: [UInt8] = []
        lower.reserveCapacity(raw.count)
        for b in raw {
            if b >= UInt8(ascii: "A"), b <= UInt8(ascii: "Z") {
                lower.append(b | 0x20)
            } else {
                lower.append(b)
            }
        }
        switch String(decoding: lower, as: UTF8.self) {
            case "iso-8859-1", "iso8859-1", "iso_8859-1", "latin1", "latin-1", "l1":
                return .iso8859_1
            case "iso-8859-15", "iso8859-15", "iso_8859-15", "latin9", "latin-9", "l9":
                return .iso8859_15
            case "windows-1252", "cp1252", "x-cp1252":
                return .windows1252
            case "us-ascii", "ascii":
                return .ascii
            default:
                return nil
        }
    }

    /// Peeks at a leading XML declaration (`<?xml ... ?>`) within the first 256 bytes and returns its declared legacy
    /// single-byte encoding, if any.
    static func declaredLegacyEncoding(in source: [UInt8], startIndex: Int) -> LegacyEncoding? {
        guard startIndex + 5 < source.count,
            source[startIndex] == UInt8(ascii: "<"),
            source[startIndex + 1] == UInt8(ascii: "?"),
            source[startIndex + 2] == UInt8(ascii: "x"),
            source[startIndex + 3] == UInt8(ascii: "m"),
            source[startIndex + 4] == UInt8(ascii: "l")
        else { return nil }
        let limit = min(source.count, startIndex + 256)
        var end: Int?
        var i = startIndex + 5
        while i + 1 < limit {
            if source[i] == UInt8(ascii: "?"), source[i + 1] == UInt8(ascii: ">") {
                end = i
                break
            }
            i += 1
        }
        guard let end else { return nil }
        let decl = source[(startIndex + 5) ..< end]
        guard let raw = XMLReader.pseudoAttribute("encoding", in: decl) else { return nil }
        return legacyEncoding(named: raw)
    }

    /// Transcodes a single-byte legacy encoding into UTF-8. Fast path copies pure ASCII directly.
    static func transcodeToUTF8(_ source: [UInt8], from encoding: LegacyEncoding, stripIllegalControls: Bool) -> [UInt8]
    {
        var out: [UInt8] = []
        out.reserveCapacity(source.count + (source.count >> 4))
        for b in source {
            if b < 0x80 {
                if stripIllegalControls, b < 0x20, b != 0x09, b != 0x0A, b != 0x0D {
                    continue
                }
                out.append(b)
            } else {
                switch encoding {
                    case .iso8859_1, .ascii:
                        // Unicode code point == byte value (U+0080..U+00FF).
                        out.append(0xC0 | (b >> 6))
                        out.append(0x80 | (b & 0x3F))
                    case .iso8859_15:
                        appendScalar(iso8859_15Scalar(b), to: &out)
                    case .windows1252:
                        appendScalar(windows1252Scalar(b), to: &out)
                }
            }
        }
        return out
    }

    /// Sanitizes raw UTF-8 bytes in lenient mode: strips illegal XML 1.0 control bytes and U+FFFE/U+FFFF, and decodes
    /// any stray non-UTF-8 byte via Windows-1252 so mixed-encoding real-world feeds never fail.
    static func sanitizeLenientUTF8(_ source: [UInt8], startIndex: Int) -> [UInt8] {
        // Fast scan: avoid allocating when the buffer is already clean XML 1.0 UTF-8.
        let isClean: Bool = source.withUnsafeBufferPointer { buf in
            guard let p = buf.baseAddress else { return true }
            let n = buf.count
            var j = startIndex
            while j < n {
                let b = unsafe p[j]
                if b < 0x80 {
                    if b < 0x20, b != 0x09, b != 0x0A, b != 0x0D { return false }
                    j &+= 1
                } else {
                    guard let len = unsafe UTF8Validation.sequenceLength(p, j, n) else { return false }
                    if len == 3, unsafe p[j] == 0xEF, unsafe p[j &+ 1] == 0xBF, unsafe p[j &+ 2] >= 0xBE {
                        return false
                    }
                    j &+= len
                }
            }
            return true
        }
        if isClean { return source }

        var out: [UInt8] = []
        out.reserveCapacity(source.count)
        if startIndex > 0 {
            out.append(contentsOf: source[..<startIndex])
        }
        source.withUnsafeBufferPointer { buf in
            guard let p = buf.baseAddress else { return }
            let n = buf.count
            var j = startIndex
            while j < n {
                let b = unsafe p[j]
                if b < 0x80 {
                    if b >= 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
                        out.append(b)
                    }
                    j &+= 1
                } else if let len = unsafe UTF8Validation.sequenceLength(p, j, n) {
                    if len == 3, unsafe p[j] == 0xEF, unsafe p[j &+ 1] == 0xBF, unsafe p[j &+ 2] >= 0xBE {
                        j &+= len
                        continue
                    }
                    for k in 0 ..< len {
                        out.append(unsafe p[j &+ k])
                    }
                    j &+= len
                } else {
                    // Stray Latin-1 / Windows-1252 byte in a UTF-8 stream.
                    appendScalar(windows1252Scalar(b), to: &out)
                    j &+= 1
                }
            }
        }
        return out
    }

    private static func appendScalar(_ scalar: UInt32, to out: inout [UInt8]) {
        if scalar < 0x80 {
            out.append(UInt8(scalar))
        } else if scalar < 0x800 {
            out.append(UInt8(0xC0 | (scalar >> 6)))
            out.append(UInt8(0x80 | (scalar & 0x3F)))
        } else if scalar < 0x10000 {
            out.append(UInt8(0xE0 | (scalar >> 12)))
            out.append(UInt8(0x80 | ((scalar >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (scalar & 0x3F)))
        } else {
            out.append(UInt8(0xF0 | (scalar >> 18)))
            out.append(UInt8(0x80 | ((scalar >> 12) & 0x3F)))
            out.append(UInt8(0x80 | ((scalar >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (scalar & 0x3F)))
        }
    }

    private static let iso8859_15Overrides: [UInt8: UInt32] = [
        0xA4: 0x20AC, 0xA6: 0x0160, 0xA8: 0x0161, 0xB4: 0x017D,
        0xB8: 0x017E, 0xBC: 0x0152, 0xBD: 0x0153, 0xBE: 0x0178
    ]

    /// Windows-1252 C1 range (`0x80...0x9F`) encoded as a 32-scalar lookup string (NUL = identity).
    private static let windows1252C1Scalars: [Unicode.Scalar] = Array(
        ("\u{20AC}\u{0000}\u{201A}\u{0192}\u{201E}\u{2026}\u{2020}\u{2021}"
            + "\u{02C6}\u{2030}\u{0160}\u{2039}\u{0152}\u{0000}\u{017D}\u{0000}"
            + "\u{0000}\u{2018}\u{2019}\u{201C}\u{201D}\u{2022}\u{2013}\u{2014}"
            + "\u{02DC}\u{2122}\u{0161}\u{203A}\u{0153}\u{0000}\u{017E}\u{0178}")
            .unicodeScalars
    )

    private static func iso8859_15Scalar(_ b: UInt8) -> UInt32 {
        iso8859_15Overrides[b] ?? UInt32(b)
    }

    private static func windows1252Scalar(_ b: UInt8) -> UInt32 {
        guard b >= 0x80, b <= 0x9F else { return UInt32(b) }
        let mapped = windows1252C1Scalars[Int(b - 0x80)].value
        return mapped == 0 ? UInt32(b) : mapped
    }
}
