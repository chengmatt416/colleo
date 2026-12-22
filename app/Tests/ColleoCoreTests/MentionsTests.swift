import Foundation
import Testing
@testable import ColleoCore

@Test func aNameIsRecognisedWhileItIsTyped() {
    #expect(Mentions.open(in: "Hi @Mi", cursor: 6)?.query == "Mi")
    #expect(Mentions.open(in: "@", cursor: 1)?.query == "")
    #expect(Mentions.open(in: "請@Mia", cursor: 5)?.query == "Mia")  // no space needed before it
    #expect(Mentions.open(in: "Hi @Mia there", cursor: 13) == nil)
    #expect(Mentions.open(in: "anna@example", cursor: 12) == nil)
    #expect(Mentions.open(in: "no name", cursor: 7) == nil)
    #expect(Mentions.open(in: "@Mia", cursor: 0) == nil && Mentions.open(in: "@", cursor: 9) == nil)
}

@Test func namesThatStartWithTheQueryComeFirst() {
    #expect(Mentions.matches("i", in: ["Mia", "Ines", "Theo"]) == ["Ines", "Mia"])
    #expect(Mentions.matches("", in: ["Mia", "Ines"]) == ["Mia", "Ines"])
}

@Test func choosingANameReplacesWhatWasTyped() {
    let m = Mentions.open(in: "👋 @mi", cursor: 6)!  // the emoji counts two
    let r = Mentions.insert("Mia", in: "👋 @mi", at: m.range)
    #expect(r.text == "👋 @Mia " && r.cursor == 8)
    let n = Mentions.insert("Mia", in: "@m please", at: NSRange(location: 0, length: 2))
    #expect(n.text == "@Mia please" && n.cursor == 5)
}
