import XCTest
@testable import ReaderModels

final class DictionaryEntryTests: XCTestCase {
    func testOnlyTheFirstMeaningIsLeft() {
        let entries = [
            "dearth | dərTH | noun [in singular] a scarcity or lack of something: there is a dearth of evidence. ORIGIN Middle English derthe (see dear, -th2).":
                "a scarcity or lack of something",
            "run | rən | verb (runs, running | ˈrəniNG |; past ran | ran |; past participle | rən |) 1 [no object] move at a speed faster than a walk, never having both feet on the ground: the dog ran | she ran 2 pass quickly":
                "move at a speed faster than a walk, never having both feet on the ground",
            "premise prem·ise | ˈpreməs | noun Logic a previous statement from which another is inferred: if the premise is true. • an assertion":
                "a previous statement from which another is inferred",
            "mouse noun (plural mice | mīs |) | mous | 1 a small rodent that typically has a pointed snout. Family Muridae: many genera":
                "a small rodent that typically has a pointed snout",
            "inordinately in·or·di·nate·ly | iˈnôrdənətlē | adverb to an unusually or disproportionately large degree; excessively: the information was vetted":
                "to an unusually or disproportionately large degree; excessively",
            "geometric | ˌjēəˈmetrik | (also geometrical) adjective 1 relating to geometry, or according to its methods. 2 (of a design) decorated with regular lines":
                "relating to geometry, or according to its methods",
        ]
        for (entry, meaning) in entries { XCTAssertEqual(DictionaryEntry.firstMeaning(entry), meaning) }
    }

    func testNamesAndUnreadableEntriesHaveNoMeaning() {
        XCTAssertNil(DictionaryEntry.firstMeaning("Banks, Ernie | baNGks | (1931–2015), US baseball player; full name Ernest Banks."))
        XCTAssertNil(DictionaryEntry.firstMeaning("dearth | dərTH | noun"))
        XCTAssertNil(DictionaryEntry.firstMeaning(""))
    }
}
