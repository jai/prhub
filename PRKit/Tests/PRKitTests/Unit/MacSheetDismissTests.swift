import CoreGraphics
@testable import PRKit
import Testing

struct MacSheetDismissTests {
    private let owner = CGRect(x: 100, y: 100, width: 1200, height: 800)
    private let sheet = CGRect(x: 420, y: 220, width: 560, height: 560)

    @Test func clickOnParentWindowOutsideSheetDismisses() {
        #expect(MacSheetOutsideClickPolicy.shouldDismiss(
            targetsOwnerWindow: true,
            isInsideSheetWindow: false,
            hasAttachedChildSheet: false,
            ownerFrameInScreen: owner,
            sheetFrameInScreen: sheet,
            clickPointInScreen: CGPoint(x: 200, y: 400)
        ))
    }

    @Test func clickInsideSheetOrAnotherWindowOrWithChildSheetDoesNotDismiss() {
        #expect(!MacSheetOutsideClickPolicy.shouldDismiss(
            targetsOwnerWindow: false,
            isInsideSheetWindow: true,
            hasAttachedChildSheet: false,
            ownerFrameInScreen: owner,
            sheetFrameInScreen: sheet,
            clickPointInScreen: CGPoint(x: 600, y: 400)
        ))
        #expect(!MacSheetOutsideClickPolicy.shouldDismiss(
            targetsOwnerWindow: true,
            isInsideSheetWindow: false,
            hasAttachedChildSheet: false,
            ownerFrameInScreen: owner,
            sheetFrameInScreen: sheet,
            clickPointInScreen: CGPoint(x: 600, y: 400)
        ))
        #expect(!MacSheetOutsideClickPolicy.shouldDismiss(
            targetsOwnerWindow: false,
            isInsideSheetWindow: false,
            hasAttachedChildSheet: false,
            ownerFrameInScreen: owner,
            sheetFrameInScreen: sheet,
            clickPointInScreen: CGPoint(x: 200, y: 400)
        ))
        #expect(!MacSheetOutsideClickPolicy.shouldDismiss(
            targetsOwnerWindow: true,
            isInsideSheetWindow: false,
            hasAttachedChildSheet: true,
            ownerFrameInScreen: owner,
            sheetFrameInScreen: sheet,
            clickPointInScreen: CGPoint(x: 200, y: 400)
        ))
        #expect(!MacSheetOutsideClickPolicy.shouldDismiss(
            targetsOwnerWindow: true,
            isInsideSheetWindow: false,
            hasAttachedChildSheet: false,
            ownerFrameInScreen: owner,
            sheetFrameInScreen: sheet,
            clickPointInScreen: CGPoint(x: 50, y: 50)
        ))
    }
}
