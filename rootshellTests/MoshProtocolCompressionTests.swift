import XCTest

@MainActor
final class MoshProtocolCompressionTests: XCTestCase {
    private let decompressedSizeLimit = 4 * 1024 * 1024

    func testAcceptsInstructionAtSizeLimit() throws {
        let input = Data(repeating: 0, count: decompressedSizeLimit)
        let compressed = try MoshProtocolCompression.zlibCompress(input)
        XCTAssertEqual(try MoshProtocolCompression.zlibDecompress(compressed), input)
    }

    func testRejectsInstructionOneByteOverLimit() throws {
        let input = Data(repeating: 0, count: decompressedSizeLimit + 1)
        let compressed = try MoshProtocolCompression.zlibCompress(input)
        XCTAssertThrowsError(try MoshProtocolCompression.zlibDecompress(compressed)) { error in
            guard let error = error as? MoshError, case .compressionError = error else {
                return XCTFail("Expected compression error, got \(error)")
            }
            XCTAssertTrue(error.isRecoverable)
        }
    }
}
