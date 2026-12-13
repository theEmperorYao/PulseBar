import AppKit
import XCTest
@testable import PulseBar

final class StatusItemRendererTests: XCTestCase {
    @MainActor
    func testCachedCaptionsAndLiveRates() async throws {
        for layout in [StatusItemRenderer.Layout.combined, .cpu] {
            for selected in [false, true] {
                for rate in [1000.0, 15000.0] {
                    let image = StatusItemRenderer.image(cores: [3, 50], usage: 26.5,
                        downloadBytesPerSecond: rate, layout: layout, selected: selected)
                    XCTAssertEqual(image.size.width, layout == .combined ? 173 : 67)
                    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation)))
                    let caption = (0..<bitmap.pixelsHigh).contains { y in
                        (0..<7).contains { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 }
                    }
                    XCTAssertTrue(caption)
                    if layout == .combined {
                        XCTAssertTrue(image.accessibilityDescription?.contains(StatusItemRenderer.rate(rate)) == true)
                    }
                }
            }
        }
    }

    @MainActor
    func testCompactRatesPromoteRoundedValues() async {
        for (bytes, expected) in [(Double.nan, "0 B/s"), (999.5, "1 KB/s"),
                                  (31_000, "31 KB/s"), (999_500, "1.0 MB/s"),
                                  (99_900_000, "99.9 MB/s"), (100_000_000, "100 MB/s"),
                                  (999_500_000, "1.0 GB/s")] {
            XCTAssertEqual(StatusItemRenderer.rate(bytes), expected)
        }
    }
}
