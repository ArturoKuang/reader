import Foundation
import ReaderCore
import XCTest

final class WordIDFixtureTests: XCTestCase {
    private static func repoRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    private static func decodeScalars(_ labels: [JSONValue]) -> [UInt32] {
        labels.compactMap { item -> UInt32? in
            guard let raw = item.string, raw.hasPrefix("U+") else { return nil }
            return UInt32(raw.dropFirst(2), radix: 16)
        }
    }

    private static func string(fromCodepoints scalars: [UInt32]) -> String {
        var view = String.UnicodeScalarView()
        for value in scalars {
            if let scalar = Unicode.Scalar(value) {
                view.append(scalar)
            }
        }
        return String(view)
    }

    func testSharedWordIDNormalizeFixture() throws {
        let url = Self.repoRoot().appendingPathComponent("docs/sync-design/spec/fixtures/word-id/normalize.json")
        let data = try Data(contentsOf: url)
        guard let root = JSONValue.parse(data: data)?.object,
              let cases = root["cases"]?.array else {
            XCTFail("Failed to parse word-id/normalize.json")
            return
        }
        XCTAssertGreaterThanOrEqual(cases.count, 27)

        for entry in cases {
            guard let object = entry.object,
                  let name = object["name"]?.string,
                  let inputLabels = object["inputCodepoints"]?.array,
                  let expectedLabels = object["expectedCodepoints"]?.array else {
                XCTFail("Malformed word-id fixture entry: \(entry)")
                continue
            }

            let inputScalars = Self.decodeScalars(inputLabels)
            let expectedScalars = Self.decodeScalars(expectedLabels)
            let input = Self.string(fromCodepoints: inputScalars)
            let expectedString = Self.string(fromCodepoints: expectedScalars)

            let normalized = WordStore.normalize(input)
            XCTAssertEqual(
                Array(normalized.unicodeScalars.map(\.value)),
                expectedScalars,
                "normalize codepoints mismatch for \(name)"
            )
            XCTAssertEqual(
                Array(normalized.utf8),
                Array(expectedString.utf8),
                "normalize UTF-8 mismatch for \(name)"
            )

            let computedWordID = normalized.isEmpty ? nil : "w_" + normalized
            let expectedWordID = object["wordId"]?.string
            XCTAssertEqual(
                computedWordID.map { Array($0.utf8) },
                expectedWordID.map { Array($0.utf8) },
                "wordId UTF-8 mismatch for \(name)"
            )
        }
    }
}
