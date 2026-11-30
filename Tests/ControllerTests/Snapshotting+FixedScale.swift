//
//  Snapshotting+FixedScale.swift
//  ControllerTests
//
//  `.image(size:)` of SnapshotTesting renders an NSView at the backing scale factor of the main
//  screen, so a Retina Mac records 2x images, a 1x display or a CI runner 1x images, and the
//  references only match on the machine that recorded them. This strategy renders into a bitmap
//  with a fixed pixel size of `scale` times the point size, independent of any screen.
//
//  The rendering still depends on the macOS major version (fonts, controls, Charts), so record on
//  the version the "Swift Package Build & Test" job runs on. The tolerance absorbs the text
//  anti-aliasing differences between minor versions and the CI runner (at most 0.9 % of the pixels
//  measured there).
//

#if os(macOS)
import AppKit
import SnapshotTesting

extension Snapshotting where Value == NSView, Format == NSImage {
    /// Renders the view at `size` points into an sRGB bitmap of `size * scale` pixels, independent of
    /// the screen. The Controller snapshots use `scale: 2`.
    static func image(size: CGSize, scale: CGFloat, precision: Float = 0.988, perceptualPrecision: Float = 0.98) -> Snapshotting {
        SimplySnapshotting.image(precision: precision, perceptualPrecision: perceptualPrecision).pullback { view in
            // The suites run on the main actor and `assertSnapshot` calls the pullback synchronously.
            MainActor.assumeIsolated {
                SnapshotLanguage.pinEnglish()
                view.frame = CGRect(origin: .zero, size: size)
                view.layoutSubtreeIfNeeded()
                let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int((size.width * scale).rounded()),
                    pixelsHigh: Int((size.height * scale).rounded()),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .calibratedRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ).unwrapped.retagging(with: .sRGB).unwrapped
                bitmap.size = size
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let image = NSImage(size: size)
                image.addRepresentation(bitmap)
                return image
            }
        }
    }
}
/// Text layout (hyphenation, line breaks) follows the process's preferred languages, which on a
/// developer Mac are the system's (e.g. German) and on the CI runner English. Pinning English in the
/// argument domain before the first text layout makes both lay out the same.
///
/// The pin has to come before any view of the process is laid out, not only before the first
/// `assertSnapshot`: the suites run in parallel in no fixed order, and one that lays out a view first
/// locks the process into the system language. Every snapshot with long text then hyphenates
/// differently ("Room-Heating" instead of "RoomHeating", about 4 % of the pixels) and ~30 snapshots
/// fail until a rerun happens to order the suites differently. Each snapshot suite therefore calls
/// this in its `init()`.
@MainActor
enum SnapshotLanguage {
    private static var isPinned = false

    static func pinEnglish() {
        guard !isPinned else { return }
        isPinned = true
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": ["en-US"], "AppleLocale": "en_US"], forName: UserDefaults.argumentDomain)
    }
}
#endif
