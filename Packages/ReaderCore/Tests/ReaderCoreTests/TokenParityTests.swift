import Foundation
import ReaderCore
import XCTest

final class TokenParityTests: XCTestCase {
    private static func tokensURL() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("spec/tokens.json")
    }

    func testHighlightPaletteMatchesSharedTokensJSON() throws {
        let data = try Data(contentsOf: Self.tokensURL())
        guard let root = JSONValue.parse(data: data)?.object,
              let highlight = root["highlight"]?.object,
              let palette = highlight["palette"]?.array else {
            XCTFail("Failed to parse spec/tokens.json")
            return
        }

        XCTAssertEqual(palette.count, HighlightPalette.count)
        XCTAssertEqual(highlight["default"]?.int, HighlightColor.yellow.rawValue)

        for (index, item) in palette.enumerated() {
            guard let row = item.object,
                  let id = row["id"]?.int,
                  let hex = row["hex"]?.string else {
                XCTFail("Invalid palette row at index \(index)")
                continue
            }
            XCTAssertEqual(id, index + 1)
            XCTAssertEqual(hex.uppercased(), "#" + HighlightPalette.hex[index].uppercased())
        }
    }
}
