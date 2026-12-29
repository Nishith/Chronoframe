import AppKit
import SwiftUI
import XCTest
@testable import ChronoframeApp

/// The two app button styles must look disabled when they are disabled (chronoframe-planning#128).
/// The renders are offscreen `ImageRenderer` images of one button, sampled for colour.
@MainActor
final class MicroDelightButtonStyleTests: XCTestCase {
    private struct Pixel: Equatable {
        var r: Double
        var g: Double
        var b: Double

        var isStrongRed: Bool { r > 0.5 && r - g > 0.3 && r - b > 0.3 }
    }

    /// The fill colour just inside the leading edge, at mid height, over a white page.
    private func fillPixel<S: ButtonStyle>(style: S, disabled: Bool) throws -> Pixel {
        let button = Button("Move to Trash") {}
            .buttonStyle(style)
            .disabled(disabled)
            .fixedSize()
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: button)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let color = try XCTUnwrap(bitmap.colorAt(x: 6, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        return Pixel(
            r: Double(color.redComponent),
            g: Double(color.greenComponent),
            b: Double(color.blueComponent)
        )
    }

    func testDisabledDestructiveButtonIsNoLongerRed() throws {
        let style = ProminentMicroDelightButtonStyle(role: .destructive)

        XCTAssertTrue(try fillPixel(style: style, disabled: false).isStrongRed, "premise: enabled is red")
        XCTAssertFalse(try fillPixel(style: style, disabled: true).isStrongRed)
    }

    func testDisabledBorderedButtonLooksDifferentFromTheEnabledOne() throws {
        let style = BorderedMicroDelightButtonStyle()

        XCTAssertNotEqual(try fillPixel(style: style, disabled: true), try fillPixel(style: style, disabled: false))
    }

    // MARK: - Appearance rules

    private typealias Appearance = MicroDelightButtonAppearance

    func testDisabledButtonsDropTheAccentFadeTheLabelAndIgnorePresses() {
        for make in [Appearance.prominent, Appearance.bordered] {
            let disabled = make(false, false, false, .standard)
            XCTAssertFalse(disabled.fillsWithAccent)
            XCTAssertFalse(disabled.labelIsOnAccent)
            XCTAssertLessThan(disabled.labelOpacity, 0.6)
            XCTAssertEqual(disabled.scale, 1)
            XCTAssertEqual(make(false, true, false, .standard), disabled, "A press changes nothing when disabled")
        }
    }

    func testIncreasedContrastDrawsADisabledButtonStronger() {
        for make in [Appearance.prominent, Appearance.bordered] {
            let standard = make(false, false, false, .standard)
            let increased = make(false, false, false, .increased)
            XCTAssertGreaterThan(increased.labelOpacity, standard.labelOpacity)
            XCTAssertGreaterThan(increased.borderOpacity, standard.borderOpacity)
            XCTAssertLessThan(increased.labelOpacity, 1, "Still reads as disabled")
        }
    }

    func testEnabledButtonsKeepTheirLookAndPressResponse() {
        let prominent = Appearance.prominent(isEnabled: true, isPressed: true, reduceMotion: false, contrast: .standard)
        XCTAssertTrue(prominent.fillsWithAccent)
        XCTAssertTrue(prominent.labelIsOnAccent)
        XCTAssertEqual(prominent.fillOpacity, 0.85)
        XCTAssertEqual(prominent.scale, 0.96)

        let bordered = Appearance.bordered(isEnabled: true, isPressed: true, reduceMotion: true, contrast: .standard)
        XCTAssertEqual(bordered.fillOpacity, 0.15)
        XCTAssertEqual(bordered.labelOpacity, 1)
        XCTAssertEqual(bordered.scale, 1, "Reduce Motion: no press scale")

        let enabledIncreased = Appearance.bordered(isEnabled: true, isPressed: false, reduceMotion: false, contrast: .increased)
        let disabledIncreased = Appearance.bordered(isEnabled: false, isPressed: false, reduceMotion: false, contrast: .increased)
        XCTAssertGreaterThan(
            enabledIncreased.borderOpacity,
            disabledIncreased.borderOpacity,
            "Under Increase Contrast, enabled bordered buttons must draw a stronger outline than disabled ones"
        )
    }
}
