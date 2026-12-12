import AemiHTML
import Testing

@Suite("HTMLScriptEscape & mXSS-Safe HTMLSanitizer")
struct HTMLSecurityTests {
    @Test("HTMLScriptEscape neutralizes </script, <script, and <!-- case-insensitively")
    func scriptAndStyleEscaping() {
        let js = "const s = \"<!-- <SCRIPT>alert(1)</ScRiPt>\";"
        let escaped = HTMLScriptEscape.escapeScript(js)
        #expect(!escaped.lowercased().contains("<!--"))
        #expect(!escaped.lowercased().contains("<script"))
        #expect(!escaped.lowercased().contains("</script"))
        #expect(escaped.contains("\\u003C!--"))
        #expect(escaped.contains("\\u003C\\/ScRiPt"))

        let css = "body{content:'</STYLE>'}"
        let safeCSS = HTMLScriptEscape.escapeStyle(css)
        #expect(!safeCSS.lowercased().contains("</style"))
        #expect(safeCSS.contains("<\\/STYLE"))
    }

    @Test("HTMLSanitizer strips scripts, event handlers, javascript: URLs, and foreign mXSS payloads")
    func sanitizerBlocksXSSAndIsIdempotent() {
        let payloads = [
            "<p onclick=\"alert(1)\">Hi <a href=\"javascript:alert(1)\">bad</a><a href=\"https://example.com\">ok</a></p>",
            "<svg><desc><img src=x onerror=alert(1)></desc></svg><p>safe</p>",
            "<math><mtext><table><mglyph><style><!--</style><img title=\"--&gt;&lt;img src=1 onerror=alert(1)&gt;\">",
            "<a href=\"  JaVa\tScRiPt:alert(1)\">tricky</a><script>evil()</script><strong>keep</strong>"
        ]
        for payload in payloads {
            let clean = HTMLSanitizer.sanitize(payload)
            #expect(!clean.lowercased().contains("<script"))
            #expect(!clean.lowercased().contains("onerror"))
            #expect(!clean.lowercased().contains("onclick"))
            #expect(!clean.lowercased().contains("javascript:"))
            #expect(!clean.lowercased().contains("<svg"))
            #expect(!clean.lowercased().contains("<math"))
            // Round-trip idempotency (mXSS invariant): sanitize(sanitize(x)) == sanitize(x).
            #expect(HTMLSanitizer.sanitize(clean) == clean)
        }
    }
}
