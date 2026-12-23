import Foundation
@testable import PRKit
import SwiftUI
import Testing

@MainActor
struct PRCardFoldRenderingTests {
    @Test(arguments: [0.25, 0.5, 0.75])
    func issue184MidFoldDoesNotPaintBeyondTheRevealedSection(_ fraction: CGFloat) throws {
        let content = Color.red
            .frame(width: 80, height: 100)
            .modifier(PRCardFoldReveal(progress: fraction))
            .background(Color.white)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let bitmap = try Bitmap(renderer.settledImage())
        let column = bitmap.width / 2
        let visibleRow = Int(CGFloat(bitmap.height) * fraction / 2)
        let hiddenRow = Int(CGFloat(bitmap.height) * (1 + fraction) / 2)

        #expect(bitmap[column, visibleRow].distance(to: Pixel(0xFFFFFF)) > 20, "the revealed rows are still visible")
        #expect(bitmap[column, hiddenRow].isNear(Pixel(0xFFFFFF)), "outgoing rows cannot paint below the fold")
    }
}
