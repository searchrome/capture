import AppKit
import Foundation
import XCTest
@testable import Capture

final class TranslationPlacementTests: XCTestCase {
    func testAIPositionsMapToSelectionPointsFromTopLeft() throws {
        let response = """
        ```json
        {"blocks":[{"original":"op de fiets","translation":"by bike","box":[100,200,600,300],"centered":true}]}
        ```
        """
        let blocks = try InPlaceTranslator.blocks(from: response, size: CGSize(width: 500, height: 200))
        let block = try XCTUnwrap(blocks.first)
        XCTAssertEqual(block.rect, CGRect(x: 50, y: 40, width: 250, height: 20))
        XCTAssertEqual(block.lines.first?.rect, block.rect)
        XCTAssertEqual(block.original, "op de fiets")
        XCTAssertEqual(block.translation, "by bike")
        XCTAssertTrue(block.centered)
        XCTAssertEqual(block.estimatedFontSize, 20.0, accuracy: 0.1)
    }

    func testOffScreenAndInvertedBoxesAreNeverDrawn() throws {
        let response = """
        {"blocks":[
          {"original":"a","translation":"A","box":[-20,50,100,100]},
          {"original":"b","translation":"B","box":[600,200,500,300]},
          {"original":"c","translation":"C","box":[900,900,1000,1000]}
        ]}
        """
        let blocks = try InPlaceTranslator.blocks(from: response, size: CGSize(width: 500, height: 200))
        XCTAssertEqual(blocks.map(\.translation), ["C"])
        XCTAssertEqual(blocks.first?.rect, CGRect(x: 450, y: 180, width: 50, height: 20))
    }

    func testNoTextAndMissingPlacementProduceDifferentErrors() {
        let size = CGSize(width: 500, height: 200)
        XCTAssertThrowsError(try InPlaceTranslator.blocks(from: #"{"blocks":[]}"#, size: size)) { error in
            guard case InPlaceTranslator.LayoutError.noText = error else { return XCTFail("Expected no text") }
        }
        XCTAssertThrowsError(try InPlaceTranslator.blocks(from: "unpositioned translation", size: size)) { error in
            guard case InPlaceTranslator.LayoutError.invalidPlacement = error else { return XCTFail("Expected invalid placement") }
        }
    }

    func testThinBoxRespectsReadableMinimumFontSize() throws {
        let response = """
        {"blocks":[
          {"original":"Sampling date:","translation":"Sampling date:","box":[20,100,200,140],"centered":false}
        ]}
        """
        let blocks = try InPlaceTranslator.blocks(from: response, size: CGSize(width: 500, height: 200))
        let block = try XCTUnwrap(blocks.first)
        XCTAssertGreaterThanOrEqual(block.estimatedFontSize, 13.0)
    }

    func testLooseTallBoxAroundShortLabelDoesNotBlowUp() throws {
        // Short label in a 80x36pt box should stay close to a readable label size, not 29pt+.
        let response = """
        {"blocks":[
          {"original":"Zelf afname","translation":"Self-sampling","box":[500,500,660,680],"centered":false}
        ]}
        """
        let blocks = try InPlaceTranslator.blocks(from: response, size: CGSize(width: 500, height: 200))
        let block = try XCTUnwrap(blocks.first)
        XCTAssertGreaterThanOrEqual(block.estimatedFontSize, 13.0)
        XCTAssertLessThanOrEqual(block.estimatedFontSize, 18.0)
    }

    func testWrappedParagraphWithoutNewlinesIsDetectedAsMultiLine() throws {
        // Long 2-line paragraph returned in a single tall box (500x38pt) with no newline.
        let response = """
        {"blocks":[
          {"original":"Uw zorgverlener heeft via ZorgDomein onderzoek voor u aangevraagd bij Star-shl. In dit bericht wordt aangegeven hoe uw bezoek tot stand komt.","translation":"Your healthcare provider has requested a test for you from Star-shl via ZorgDomein. This message explains how your appointment is arranged.","box":[20,100,920,480],"centered":false}
        ]}
        """
        let blocks = try InPlaceTranslator.blocks(from: response, size: CGSize(width: 500, height: 100))
        let block = try XCTUnwrap(blocks.first)
        XCTAssertTrue(block.isMultiLine)
        XCTAssertGreaterThanOrEqual(block.estimatedFontSize, 13.0)
        XCTAssertLessThanOrEqual(block.estimatedFontSize, 18.0)
    }

    func testMultiLineBlockFittingKeepsFontNearOriginalSize() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let longTranslation = "This translated sentence is much longer than the original text and wraps onto several lines."
        let fitted = TranslationOverlay.fitBlockFontSize(
            longTranslation, width: 140, maxHeight: 28, fontSize: 16, paragraphStyle: paragraph
        )
        // Must stay near 16pt (>= 85% of original) instead of shrinking down to 7pt.
        XCTAssertGreaterThanOrEqual(fitted.size, 13.5)
        XCTAssertLessThanOrEqual(fitted.size, 16.0)
    }

    func testSquarePaddedWideSelectionMapsYCoordinatesWithoutCompression() throws {
        // Wide 800x120 selection padded to 800x800 (contentRatio = 1.0 x 0.15).
        // Model returns y in 0..150 across the square image.
        let size = CGSize(width: 800, height: 120)
        let ratio = CGSize(width: 1.0, height: 0.15)
        let response = """
        {"blocks":[
          {"original":"Waarom krijg ik dit bericht?","translation":"Why am I receiving this message?","box":[20,15,320,40],"centered":false},
          {"original":"Uw zorgverlener heeft onderzoek aangevraagd.","translation":"Your healthcare provider requested an examination.","box":[20,55,950,80],"centered":false},
          {"original":"hoe uw bezoek tot stand komt.","translation":"how your visit is arranged.","box":[20,95,620,120],"centered":false}
        ]}
        """
        let blocks = try InPlaceTranslator.blocks(from: response, size: size, contentRatio: ratio)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[0].rect.minY, 12.0, accuracy: 0.5)
        XCTAssertEqual(blocks[1].rect.minY, 44.0, accuracy: 0.5)
        XCTAssertEqual(blocks[2].rect.minY, 76.0, accuracy: 0.5)
        XCTAssertGreaterThan(blocks[1].rect.minY, blocks[0].rect.maxY)
        XCTAssertGreaterThan(blocks[2].rect.minY, blocks[1].rect.maxY)
    }

    func testSquareLLMImagePlacesCaptureAtTopLeftOfSquareCanvas() throws {
        let width = 200
        let height = 50
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return XCTFail("Failed to allocate context")
        }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try XCTUnwrap(context.makeImage())
        let capture = CaptureResult(
            image: cgImage, rect: CGRect(x: 0, y: 0, width: 200, height: 50),
            displayID: CGMainDisplayID(), scale: 1
        )
        let square = capture.squareLLMImage(maxSide: 500, compressed: false)
        XCTAssertEqual(square.contentRatio.width, 1.0, accuracy: 0.001)
        XCTAssertEqual(square.contentRatio.height, 0.25, accuracy: 0.001)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: square.data))
        XCTAssertEqual(rep.pixelsWide, 200)
        XCTAssertEqual(rep.pixelsHigh, 200)
        // Top-left pixel (y=10) must be white content; bottom pixel (y=180) must be dark padding.
        let topColor = try XCTUnwrap(rep.colorAt(x: 10, y: 10)?.usingColorSpace(.deviceRGB))
        let bottomColor = try XCTUnwrap(rep.colorAt(x: 10, y: 180)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(topColor.redComponent, 0.9)
        XCTAssertLessThan(bottomColor.redComponent, 0.3)
    }

    func testVerticalOverlapResolverSeparatesStackedPillsAndKeepsColumns() {
        let patches = [
            CGRect(x: 20, y: 4, width: 280, height: 20),
            CGRect(x: 20, y: 11, width: 500, height: 20),
            CGRect(x: 20, y: 18, width: 380, height: 20),
            // Side-by-side column on row 1 should not be pushed down.
            CGRect(x: 340, y: 5, width: 120, height: 20)
        ]
        let anchors: [CGFloat] = [4, 11, 18, 5]
        let shifts = TranslationOverlay.resolveVerticalOverlaps(patches: patches, anchors: anchors, spacing: 2)
        let resolved = zip(patches, shifts).map { $0.offsetBy(dx: 0, dy: $1) }
        XCTAssertEqual(shifts[0], 0)
        XCTAssertEqual(shifts[3], 0)
        XCTAssertGreaterThanOrEqual(resolved[1].minY, resolved[0].maxY + 2)
        XCTAssertGreaterThanOrEqual(resolved[2].minY, resolved[1].maxY + 2)
    }
}
