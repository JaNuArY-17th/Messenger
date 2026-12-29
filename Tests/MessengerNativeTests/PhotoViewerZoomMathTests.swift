import CoreGraphics
import XCTest
@testable import MessengerNative

final class PhotoViewerZoomMathTests: XCTestCase {
    func testFittedSizePreservesAspectRatio() {
        let landscape = PhotoViewerZoomMath.fittedSize(
            imageSize: CGSize(width: 2000, height: 1000),
            availableSize: CGSize(width: 800, height: 600)
        )
        XCTAssertEqual(landscape.width, 800, accuracy: 0.01)
        XCTAssertEqual(landscape.height, 400, accuracy: 0.01)

        let portrait = PhotoViewerZoomMath.fittedSize(
            imageSize: CGSize(width: 1000, height: 2000),
            availableSize: CGSize(width: 800, height: 600)
        )
        XCTAssertEqual(portrait.width, 300, accuracy: 0.01)
        XCTAssertEqual(portrait.height, 600, accuracy: 0.01)
    }

    func testClampedScaleRespectsBounds() {
        XCTAssertEqual(PhotoViewerZoomMath.clampedScale(0.2), PhotoViewerZoomMath.minScale)
        XCTAssertEqual(PhotoViewerZoomMath.clampedScale(12.0), PhotoViewerZoomMath.maxScale)
        XCTAssertEqual(PhotoViewerZoomMath.clampedScale(2.5), 2.5)
        XCTAssertEqual(PhotoViewerZoomMath.clampedScale(.nan), PhotoViewerZoomMath.minScale)
    }

    func testClampedOffsetReturnsZeroAtBaseScaleAndClampsWhenZoomed() {
        let fitted = CGSize(width: 500, height: 400)
        let viewport = CGSize(width: 500, height: 400)

        let base = PhotoViewerZoomMath.clampedOffset(
            CGSize(width: 120, height: -80),
            scale: 1.0,
            fittedSize: fitted,
            viewportSize: viewport
        )
        XCTAssertEqual(base, .zero)

        let zoomed = PhotoViewerZoomMath.clampedOffset(
            CGSize(width: 500, height: -500),
            scale: 2.0,
            fittedSize: fitted,
            viewportSize: viewport
        )
        XCTAssertEqual(zoomed.width, 250, accuracy: 0.01)
        XCTAssertEqual(zoomed.height, -200, accuracy: 0.01)
    }

    func testZoomedStateKeepsCursorPointAnchored() {
        let fitted = CGSize(width: 600, height: 400)
        let viewport = CGSize(width: 600, height: 400)
        let anchor = CGPoint(x: 100, y: -50)

        let next = PhotoViewerZoomMath.zoomedState(
            currentScale: 1.0,
            currentOffset: .zero,
            targetScale: 2.0,
            anchorFromCenter: anchor,
            fittedSize: fitted,
            viewportSize: viewport
        )

        XCTAssertEqual(next.scale, 2.0, accuracy: 0.001)
        // Before zoom: local point under cursor is anchor (100, -50).
        // After zoom: local * 2.0 + offset should still equal anchor (100, -50).
        let projectedX = anchor.x * next.scale + next.offset.width
        let projectedY = anchor.y * next.scale + next.offset.height
        XCTAssertEqual(projectedX, anchor.x, accuracy: 0.01)
        XCTAssertEqual(projectedY, anchor.y, accuracy: 0.01)
    }

    func testZoomingBackToMinScaleResetsOffset() {
        let fitted = CGSize(width: 600, height: 400)
        let viewport = CGSize(width: 600, height: 400)

        let reset = PhotoViewerZoomMath.zoomedState(
            currentScale: 3.0,
            currentOffset: CGSize(width: 180, height: -90),
            targetScale: 0.8,
            anchorFromCenter: CGPoint(x: 80, y: 40),
            fittedSize: fitted,
            viewportSize: viewport
        )

        XCTAssertEqual(reset.scale, 1.0, accuracy: 0.001)
        XCTAssertEqual(reset.offset, .zero)
    }
}
