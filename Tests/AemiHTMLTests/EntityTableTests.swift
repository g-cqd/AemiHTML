import AemiHTMLEntities
import Testing

@Suite("HTML5 named entity lookup")
struct EntityTableTests {
    @Test func `lookupSemicolon matches standard entities and rejects legacy-only without semicolon`() {
        let amp = EntityTable.lookupSemicolon(Array("amp".utf8))
        #expect(amp == EntityTable.Entity(first: 0x26, second: nil))

        let copy = EntityTable.lookupSemicolon(Array("copy".utf8))
        #expect(copy == EntityTable.Entity(first: 0xA9, second: nil))

        let two = EntityTable.lookupSemicolon(Array("NotEqualTilde".utf8))
        #expect(two == EntityTable.Entity(first: 0x2242, second: 0x0338))

        let longest = EntityTable.lookupSemicolon(Array("CounterClockwiseContourIntegral".utf8))
        #expect(longest == EntityTable.Entity(first: 0x2233, second: nil))

        #expect(EntityTable.lookupSemicolon(Array("notAnEntity".utf8)) == nil)
        #expect(EntityTable.lookupSemicolon(Array("a".utf8)) == nil)
    }
}
