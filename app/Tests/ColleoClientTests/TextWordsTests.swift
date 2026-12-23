import ColleoCore
import SwiftUI
import Testing
@testable import ColleoClient

@Suite(.serialized) struct TextWordsTests {
    @Test func everyPlainTextIsLookedUp() {
        Words.shared.use("de", ["Allow": "Erlauben", "{0} asks": "{0} fragt"])
        defer { Words.shared.use("en", [:]) }
        let value = "Allow", who = "Mia"
        #expect(Text(value) == Text(verbatim: "Erlauben"))
        #expect(Text("Allow") == Text(verbatim: "Erlauben"))
        #expect(Text("\(who) asks") == Text(verbatim: "Mia fragt"))
        #expect(Text(verbatim: value) == Text(verbatim: "Allow"))
    }
}
