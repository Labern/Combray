import XCTest
@testable import CombrayCore

/// The no-model fallback for on-device transcription: line ordering and the metadata heuristics.
final class OnDeviceTranscriberTests: XCTestCase {
    func testLayoutOrdersTopToBottomAndBreaksParagraphs() {
        typealias L = OnDeviceTranscriber.Line
        let lines = [
            L(text: "second", confidence: 1, box: CGRect(x: 0.1, y: 0.80, width: 0.5, height: 0.04)),
            L(text: "first",  confidence: 1, box: CGRect(x: 0.1, y: 0.85, width: 0.5, height: 0.04)),
            L(text: "new para", confidence: 1, box: CGRect(x: 0.1, y: 0.60, width: 0.5, height: 0.04)),
        ]
        XCTAssertEqual(OnDeviceTranscriber.layout(lines), "first\nsecond\n\nnew para")
    }

    func testHeuristicsFindRecipientSenderAndDate() {
        let text = """
        12 March 1962
        My dearest Tom,
        The garden is lovely this spring.
        All my love,
        Anne xx
        """
        let r = OnDeviceTranscriber.heuristicMetadata(text)
        XCTAssertEqual(r.recipients, ["Tom"])
        XCTAssertEqual(r.sender, "Anne")
        XCTAssertEqual(r.document_type, "letter")
        XCTAssertTrue(r.date.value.contains("1962"))
    }
}
