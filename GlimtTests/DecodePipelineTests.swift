import XCTest
@testable import Glimt

@MainActor
final class DecodePipelineTests: XCTestCase {
    /// Show on Another Screen can raise the preview size while a decode for the Mac's screen is under way.
    func testPreviewForTheOldScreenSizeNeverArrives() async throws {
        let directory = try Fixtures.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try Fixtures.image(at: directory.appendingPathComponent("large.jpg"), width: 3000, height: 2000)

        let pipeline = DecodePipeline()
        var sides: [Int] = []
        let done = expectation(description: "decoded at the new size")
        pipeline.onResult = { _, image in
            sides.append(image?.longestSide ?? 0)
            done.fulfill()
        }
        let request = DecodePipeline.Request(key: .init(url: url, level: .preview), priority: .veryHigh)
        pipeline.screenPixels = CGSize(width: 600, height: 400)
        pipeline.setWanted([request])
        pipeline.screenPixels = CGSize(width: 2400, height: 1600)
        pipeline.setWanted([request])
        await fulfillment(of: [done], timeout: 10)
        XCTAssertEqual(sides, [2400])
        XCTAssertEqual(pipeline.image(for: url, level: .preview)?.longestSide, 2400)
    }
}
