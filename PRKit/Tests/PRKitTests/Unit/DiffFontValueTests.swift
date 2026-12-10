import CoreGraphics
@testable import PRKit
import PRKitDesign
import Testing

struct DiffFontValueTests {
    @Test func aSizeIsHeldToTheRangeInWholePoints() {
        #expect(DiffFont(face: .menlo, size: 4).size == 9)
        #expect(DiffFont(face: .menlo, size: 40).size == 20)
        #expect(DiffFont(face: .menlo, size: 13.4).size == 13)
    }

    /// What `AppStorage(diffFontIn:)` reads as `standard`: a stored value that is no font.
    @Test(arguments: ["", "menlo", "menlo:", "comicSans:12", "menlo:big", "menlo:8", "menlo:21", "menlo:12:1"])
    func aBadStoredValueIsNoFont(stored: String) {
        #expect(DiffFont(rawValue: stored) == nil)
    }

    @Test func textSizeScalesTheCodeAndTheHeader() {
        let large = DiffMetrics.pointSizes(.standard, scale: 1.5)
        #expect(large.code == 18)
        #expect(large.header == 21)
    }

    /// The system's font is asked for until it comes, by count, and never goes missing.
    @MainActor @Test(arguments: 0 ... 4) func aSystemFontThatIsNotThereIsAskedForAgain(nils: Int) throws {
        let system = try #require(PlatformFont(name: "Courier", size: 12))
        var asked = 0
        let font = DiffFont.systemMonospaced(points: 12, attempts: 3) {
            asked += 1
            return asked > nils ? system : nil
        }
        #expect(asked == min(nils + 1, 3))
        #expect(font.fontName == (nils < 3 ? system.fontName : "Menlo-Regular"))
        #expect(font.pointSize == 12)
    }
}
