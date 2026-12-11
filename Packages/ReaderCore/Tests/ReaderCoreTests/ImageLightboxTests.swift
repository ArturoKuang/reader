import Foundation
import XCTest
@testable import ReaderCore

final class ImageLightboxTests: XCTestCase {
    func testFitSizeScalesDownLargeImagesAndPreservesAspectRatio() {
        let fitted = ImageLightboxMath.fitSize(
            image: ImageLightboxSize(width: 4000, height: 2000),
            viewport: ImageLightboxSize(width: 1096, height: 696),
            padding: 48
        )
        XCTAssertEqual(fitted.width, 1000, accuracy: 0.01)
        XCTAssertEqual(fitted.height, 500, accuracy: 0.01)
    }

    func testFitSizeUpscalesSmallImagesWithinLimit() {
        let raster = ImageLightboxMath.fitSize(
            image: ImageLightboxSize(width: 100, height: 50),
            viewport: ImageLightboxSize(width: 1200, height: 800),
            padding: 48,
            maxUpscale: ImageLightboxMath.rasterMaxUpscale
        )
        XCTAssertEqual(raster.width, 400, accuracy: 0.01)
        XCTAssertEqual(raster.height, 200, accuracy: 0.01)

        let vector = ImageLightboxMath.fitSize(
            image: ImageLightboxSize(width: 120, height: 40),
            viewport: ImageLightboxSize(width: 1096, height: 696),
            padding: 48,
            maxUpscale: ImageLightboxMath.vectorMaxUpscale
        )
        XCTAssertEqual(vector.width, 1000, accuracy: 0.01)
        XCTAssertEqual(vector.height, 1000.0 / 3.0, accuracy: 0.01)
    }

    func testFitSizeRejectsNonPositiveOrNonFiniteDimensions() {
        XCTAssertEqual(
            ImageLightboxMath.fitSize(image: ImageLightboxSize(width: 0, height: 100), viewport: ImageLightboxSize(width: 800, height: 600)),
            ImageLightboxSize(width: 0, height: 0)
        )
        XCTAssertEqual(
            ImageLightboxMath.fitSize(image: ImageLightboxSize(width: .nan, height: 100), viewport: ImageLightboxSize(width: 800, height: 600)),
            ImageLightboxSize(width: 0, height: 0)
        )
    }

    func testPinchStepToggleAndZoomLabelClampProperly() {
        XCTAssertEqual(ImageLightboxMath.clampMagnification(0.2), ImageLightboxMath.minMagnification)
        XCTAssertEqual(ImageLightboxMath.clampMagnification(42.0), ImageLightboxMath.maxMagnification)
        XCTAssertEqual(ImageLightboxMath.clampMagnification(.nan), ImageLightboxMath.minMagnification)

        XCTAssertEqual(ImageLightboxMath.applyPinchDelta(current: 1.0, delta: 0.5), 1.5, accuracy: 0.001)
        XCTAssertEqual(ImageLightboxMath.applyPinchDelta(current: 2.0, delta: -0.75), 1.0, accuracy: 0.001)
        XCTAssertEqual(ImageLightboxMath.applyPinchDelta(current: 6.0, delta: 1.0), 8.0, accuracy: 0.001)

        let steppedUp = ImageLightboxMath.stepMagnification(from: 1.0, zoomIn: true)
        XCTAssertEqual(steppedUp, 1.25, accuracy: 0.001)
        let steppedBack = ImageLightboxMath.stepMagnification(from: steppedUp, zoomIn: false)
        XCTAssertEqual(steppedBack, 1.0, accuracy: 0.001)

        XCTAssertEqual(ImageLightboxMath.toggleMagnification(from: 1.0), ImageLightboxMath.doubleClickZoom)
        XCTAssertEqual(ImageLightboxMath.toggleMagnification(from: 2.5), ImageLightboxMath.minMagnification)

        XCTAssertEqual(ImageLightboxMath.zoomLabel(for: 1.0), "100%")
        XCTAssertEqual(ImageLightboxMath.zoomLabel(for: 2.496), "250%")
    }

    func testClickableAndPDFScanFilters() {
        XCTAssertFalse(ImageLightboxMath.isClickableImage(width: 16, height: 16))
        XCTAssertTrue(ImageLightboxMath.isClickableImage(width: 120, height: 40))
        XCTAssertFalse(ImageLightboxMath.isClickableSVG(width: 32, height: 32))
        XCTAssertTrue(ImageLightboxMath.isClickableSVG(width: 120, height: 60))

        let page = ImageLightboxRect(x: 0, y: 0, width: 612, height: 792)
        let figure = ImageLightboxRect(x: 72, y: 200, width: 320, height: 220)
        let fullScan = ImageLightboxRect(x: 0, y: 0, width: 600, height: 780)
        let tinyLogo = ImageLightboxRect(x: 20, y: 20, width: 24, height: 24)

        XCTAssertTrue(ImageLightboxMath.isPDFImageCandidate(imageRect: figure, pageRect: page))
        XCTAssertFalse(ImageLightboxMath.isPDFImageCandidate(imageRect: fullScan, pageRect: page))
        XCTAssertFalse(ImageLightboxMath.isPDFImageCandidate(imageRect: tinyLogo, pageRect: page))
    }

    func testWebBridgeMessageParsesOpenImagePayloads() {
        let img = WebBridgeMessage.parse([
            "kind": "open-image",
            "src": "reader-local://file/tmp/assets/tide.svg",
            "alt": "Tide chart",
            "width": 120.0,
            "height": 40.0,
        ])
        XCTAssertEqual(
            img,
            .openImage(WebImagePayload(
                src: "reader-local://file/tmp/assets/tide.svg",
                svgMarkup: nil,
                alt: "Tide chart",
                naturalWidth: 120,
                naturalHeight: 40,
                backgroundColor: nil
            ))
        )

        let mermaid = WebBridgeMessage.parse([
            "kind": "open-image",
            "svg": "<svg viewBox=\"0 0 100 50\"></svg>",
            "alt": "Diagram",
            "width": 100,
            "height": 50,
            "background": "#1c1c1e",
        ])
        XCTAssertEqual(
            mermaid,
            .openImage(WebImagePayload(
                src: nil,
                svgMarkup: "<svg viewBox=\"0 0 100 50\"></svg>",
                alt: "Diagram",
                naturalWidth: 100,
                naturalHeight: 50,
                backgroundColor: "#1c1c1e"
            ))
        )

        // Missing both src and svg is rejected.
        XCTAssertNil(WebBridgeMessage.parse(["kind": "open-image", "alt": "Empty"]))
    }

    func testEPUBImageSourceRewritingResolvesRelativePathsAndBlocksTraversal() {
        let html = """
        <body>
        <a href="two.xhtml">Next</a>
        <p><img src="images/chart-1.svg" alt="Chart 1"/></p>
        <p><img src="../Images/fig%202.png" alt="Fig 2"/></p>
        <p><img src="data:image/png;base64,AAAA"/></p>
        <p><img src="../../../../etc/passwd"/></p>
        <svg><image xlink:href="images/cover.jpg" width="600" height="800"/></svg>
        </body>
        """
        let rewritten = WebHTMLBuilder.rewriteEPUBImageSources(
            in: html,
            itemHref: "Text/one.xhtml",
            epubPrefix: "OPS/",
            epubRootPath: "/tmp/cache/book"
        )
        XCTAssertTrue(rewritten.contains(#"<a href="two.xhtml">Next</a>"#))
        XCTAssertTrue(rewritten.contains(#"src="reader-local://file/tmp/cache/book/OPS/Text/images/chart-1.svg""#))
        XCTAssertTrue(rewritten.contains(#"src="reader-local://file/tmp/cache/book/OPS/Images/fig%202.png""#))
        XCTAssertTrue(rewritten.contains(#"src="data:image/png;base64,AAAA""#))
        XCTAssertTrue(rewritten.contains(#"src="../../../../etc/passwd""#))
        XCTAssertTrue(rewritten.contains(#"xlink:href="reader-local://file/tmp/cache/book/OPS/Text/images/cover.jpg""#))
    }
}
