import Foundation
import Testing
@testable import ColleoCore

@Suite struct WordsTests {
    private func words() -> Words {
        let w = Words()
        w.use("de", ["Allow": "Erlauben", "{0} asks": "{0} fragt", "{0} of {1} steps": "{1} Schritte, {0} fertig", "{0} asks to delete {1}": "{0} möchte {1} löschen", "{0}: {1}": "{1}: {0}", "everyone": "alle", "{0} project{1}": "{0} Projekte"])
        return w
    }

    @Test func wholeSentencesAndPatterns() {
        let w = words()
        #expect(w("Allow") == "Erlauben")
        #expect(w("Mia asks") == "Mia fragt")
        #expect(w("2 of 5 steps") == "5 Schritte, 2 fertig")
        #expect(w("everyone asks") == "alle fragt")
        #expect(w("3 projects") == "3 Projekte")
        #expect(w("1 project") == "1 Projekte")
    }

    @Test func theLongerPatternWinsAndValuesStayAsTheyAre() {
        let w = words()
        #expect(w("Mia asks to delete report.pdf") == "Mia möchte report.pdf löschen")
        #expect(w("{1} asks to delete {0}") == "{1} möchte {0} löschen")
    }

    @Test func unknownTextStaysEnglish() {
        let w = words()
        #expect(w("Something else") == "Something else")
        #expect(w("note: hello") == "note: hello") // a pattern without words of its own is not used
        #expect(w(" asks") == " asks")
        w.use("en", [:])
        #expect(w("Allow") == "Allow")
    }

    @Test func sentencesPutTogetherAreTranslatedAsAWholeOrNotAtAll() {
        let w = Words()
        w.use("de", ["Sends your screen to {0}.": "Sendet den Bildschirm an {0}.", "Memory is on.": "Gedächtnis an.", "Use {0}": "{0} nehmen"])
        #expect(w("Sends your screen to OpenAI. Memory is on.") == "Sendet den Bildschirm an OpenAI. Gedächtnis an.")
        #expect(w("Memory is on. And something new.") == "Memory is on. And something new.")
        #expect(w("Use Parakeet v3") == "Parakeet v3 nehmen")
        #expect(w("Use the blue one for the title") == "Use the blue one for the title")
    }

    @Test func pickingALanguage() {
        let have: Set = ["zh-Hant", "zh-Hans", "pt-BR", "de", "nb"]
        #expect(Words.pick(chosen: nil, preferred: ["zh-Hant-TW", "en-US"], have: have) == "zh-Hant")
        #expect(Words.pick(chosen: nil, preferred: ["zh-HK"], have: have) == "zh-Hant")
        #expect(Words.pick(chosen: nil, preferred: ["zh-CN"], have: have) == "zh-Hans")
        #expect(Words.pick(chosen: nil, preferred: ["pt-PT"], have: have) == "pt-BR")
        #expect(Words.pick(chosen: nil, preferred: ["no", "de"], have: have) == "nb")
        #expect(Words.pick(chosen: nil, preferred: ["en-GB", "de-DE"], have: have) == "en")
        #expect(Words.pick(chosen: nil, preferred: ["sw", "de-AT"], have: have) == "de")
        #expect(Words.pick(chosen: "de", preferred: ["zh-TW"], have: have) == "de")
        #expect(Words.pick(chosen: "xx", preferred: [], have: have) == "en")
    }
}
