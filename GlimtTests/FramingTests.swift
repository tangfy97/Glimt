import XCTest
@testable import Glimt

final class FramingTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    func testWholePictureIsCentred() {
        let frame = ViewerPicture.Framing().frame(for: CGSize(width: 6000, height: 4000), in: screen, enlarging: false)
        XCTAssertEqual(frame, CGRect(x: 150, y: 0, width: 1620, height: 1080))
    }

    func testSmallPictureIsEnlargedOnlyWhenAsked() {
        let size = CGSize(width: 192, height: 108)
        XCTAssertEqual(ViewerPicture.Framing().frame(for: size, in: screen, enlarging: false), CGRect(x: 864, y: 486, width: 192, height: 108))
        XCTAssertEqual(ViewerPicture.Framing().frame(for: size, in: screen, enlarging: true), screen)
    }

    func testZoomKeepsThePointInTheMiddle() {
        let framing = ViewerPicture.Framing(zoom: 4, center: CGPoint(x: 0.4, y: 0.6))
        let frame = framing.frame(for: CGSize(width: 1920, height: 1080), in: screen, enlarging: false)
        XCTAssertEqual(frame.minX + 0.4 * frame.width, screen.midX, accuracy: 0.001)
        XCTAssertEqual(frame.minY + 0.6 * frame.height, screen.midY, accuracy: 0.001)
    }

    /// The Mac's window and the other screen differ in shape, so a corner in view there may not fill it.
    func testZoomedPictureLeavesNoGapAtTheEdge() {
        let framing = ViewerPicture.Framing(zoom: 2, center: .zero)
        let frame = framing.frame(for: CGSize(width: 1920, height: 1080), in: screen, enlarging: false)
        XCTAssertEqual(frame.origin, .zero)
    }
}
