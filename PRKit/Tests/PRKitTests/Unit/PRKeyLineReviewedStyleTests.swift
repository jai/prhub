@testable import PRKit
import SwiftUI
import Testing

/// Unit tests for the key-line note's Reviewed state-to-style mapping (Variant A).
@MainActor
struct PRKeyLineReviewedStyleTests {
    @Test func unreviewedStateUsesAccentFullOpacityAndOpenCircle() {
        let style = PRKeyLineReviewedStyle(isReviewed: false)
        #expect(!style.isReviewed)
        #expect(style.buttonSymbol == "circle")
        #expect(style.buttonTone == .accent)
        #expect(style.buttonColor == Color.accentColor)
        #expect(style.buttonLabelOpacity == 1)
        #expect(style.bodyOpacity == 1)
        #expect(style.accessibilityLabel == "Reviewed")
        #expect(style.accessibilityValue == "not checked")
    }

    @Test func reviewedStateUsesToneGoodFadedOpacityAndFilledTick() {
        let style = PRKeyLineReviewedStyle(isReviewed: true)
        #expect(style.isReviewed)
        #expect(style.buttonSymbol == "checkmark.circle.fill")
        #expect(style.buttonTone == .done)
        #expect(style.buttonColor == Color.toneGood)
        #expect(style.buttonLabelOpacity == PRStyle.doneOpacity)
        #expect(style.bodyOpacity == PRStyle.doneOpacity)
        #expect(style.buttonLabelOpacity > 0 && style.buttonLabelOpacity < 1)
        #expect(style.accessibilityLabel == "Reviewed")
        #expect(style.accessibilityValue == "checked")
    }

    @Test func unmarkingReversesBackToExactInitialStyle() {
        let initial = PRKeyLineReviewedStyle(isReviewed: false)
        let reviewed = PRKeyLineReviewedStyle(isReviewed: true)
        let unmarked = PRKeyLineReviewedStyle(isReviewed: false)
        #expect(initial != reviewed)
        #expect(unmarked == initial)
    }

    @Test func increaseContrastEnforcesAccessibleOpacityFloorsWhenReviewed() {
        let unreviewed = PRKeyLineReviewedStyle(isReviewed: false, contrast: .increased)
        #expect(unreviewed.bodyOpacity == 1)
        #expect(unreviewed.buttonLabelOpacity == 1)
        #expect(unreviewed.buttonTone == .accent)

        let reviewed = PRKeyLineReviewedStyle(isReviewed: true, contrast: .increased)
        #expect(reviewed.contrast == .increased)
        #expect(reviewed.buttonSymbol == "checkmark.circle.fill")
        #expect(reviewed.buttonTone == .done)
        #expect(reviewed.buttonColor == Color.toneGood)
        #expect(reviewed.bodyOpacity == 0.65)
        #expect(reviewed.buttonLabelOpacity == 0.80)
        #expect(reviewed.bodyOpacity >= PRKeyLineReviewedStyle.increasedContrastBodyOpacity)
        #expect(reviewed.buttonLabelOpacity >= PRKeyLineReviewedStyle.increasedContrastButtonLabelOpacity)
        #expect(reviewed.accessibilityLabel == "Reviewed")
        #expect(reviewed.accessibilityValue == "checked")

        let standard = PRKeyLineReviewedStyle(isReviewed: true, contrast: .standard)
        #expect(standard.bodyOpacity == PRStyle.doneOpacity)
        #expect(standard.buttonLabelOpacity == PRStyle.doneOpacity)
        #expect(PRStyle.doneOpacity == 0.45, "shared PRStyle.doneOpacity token stays untouched")
    }

    @Test func motionUsesSingleSwapTransitionAndDisablesUnderReduceMotion() {
        #expect(PRKeyLineReviewedStyle.transitionAnimation(reduceMotion: false) == AppMotion.swap)
        #expect(PRKeyLineReviewedStyle.transitionAnimation(reduceMotion: true) == nil)
        #expect(PRKeyLineReviewedStyle.usesSymbolReplace(reduceMotion: false))
        #expect(!PRKeyLineReviewedStyle.usesSymbolReplace(reduceMotion: true))

        var animated = Transaction(animation: AppMotion.fold)
        PRKeyLineReviewedStyle.applyTransition(to: &animated, reduceMotion: false)
        #expect(animated.animation == AppMotion.swap)
        #expect(!animated.disablesAnimations)

        var reduced = Transaction(animation: AppMotion.fold)
        PRKeyLineReviewedStyle.applyTransition(to: &reduced, reduceMotion: true)
        #expect(reduced.animation == nil)
        #expect(reduced.disablesAnimations)
    }
}
