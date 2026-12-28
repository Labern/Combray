import XCTest
@testable import CombrayCore

final class LocalAccessTests: XCTestCase {
    private let access = LocalAccess(key: "abc23xyzqr")

    private func request(_ target: String, _ headers: String..., method: String = "GET") -> LocalAccess.Request {
        LocalAccess.Request(header: (["\(method) \(target) HTTP/1.1"] + headers).joined(separator: "\r\n"))!
    }

    func testNothingWithoutTheKey() {
        for t in ["/", "/?k=", "/?k=abc23xyzq", "/?k=abc23xyzqrr", "/?k=ABC23XYZQR", "/?K=abc23xyzqr", "/img?p=credentials.json"] {
            XCTAssertFalse(access.hasKey(request(t)), t)
            XCTAssertFalse(access.hasCookie(request(t)), t)
        }
        XCTAssertFalse(access.hasCookie(request("/", "Cookie: combray=wrongwrong")))
        XCTAssertFalse(access.hasCookie(request("/", "Cookie: xcombray=abc23xyzqr")))
        XCTAssertTrue(access.hasKey(request("/?k=abc23xyzqr")))
        XCTAssertTrue(access.hasCookie(request("/", "cookie: a=b; combray=abc23xyzqr")))
    }

    func testKeysAreNew() {
        XCTAssertEqual(Set((0..<200).map { _ in LocalAccess().key }).count, 200)
        XCTAssertEqual(LocalAccess().key.count, 10)
    }

    func testOnlyThisMacsOwnAddresses() {
        let names = ["localhost:8788", "192.168.1.5:8788"]
        XCTAssertTrue(LocalAccess.isAddressedHere(request("/", "Host: localhost:8788"), names: names))
        for h in ["Host: evil.example:8788", "Host: localhost:8788.evil.example", "Host: ", "X: y"] {
            XCTAssertFalse(LocalAccess.isAddressedHere(request("/", h), names: names), h)
        }
    }

    func testOnlyPhotographsInsideLetters() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let letters = root.appendingPathComponent("Letters")
        let one = letters.appendingPathComponent("1")
        try fm.createDirectory(at: one, withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("LettersToo"), withIntermediateDirectories: true)
        for f in ["Letters/1/a b.jpg", "Letters/1/scan.HEIC", "Letters/1/letter.json", "credentials.json",
                  "credentials.jpg", "combray.sqlite", "LettersToo/x.jpg"] {
            try Data("x".utf8).write(to: root.appendingPathComponent(f))
        }
        try fm.createSymbolicLink(at: one.appendingPathComponent("link.jpg"),
                                  withDestinationURL: root.appendingPathComponent("credentials.json"))
        XCTAssertNotNil(LocalAccess.photo("Letters/1/a b.jpg", lettersDir: letters))
        XCTAssertNotNil(LocalAccess.photo("Letters/1/scan.HEIC", lettersDir: letters))
        for p in ["credentials.json", "credentials.jpg", "combray.sqlite", "Letters/1/letter.json",
                  "Letters/../credentials.jpg", "Letters/1/../../credentials.jpg", "LettersToo/x.jpg",
                  "/etc/hosts", "Letters/1/link.jpg", "Letters/1", "", "Letters/1/a b.jpg\0.png"] {
            XCTAssertNil(LocalAccess.photo(p, lettersDir: letters), p)
        }
    }

    func testUploadNames() {
        for b in ["../../x", "a/b", "", "é", "a.b", String(repeating: "a", count: 41)] {
            XCTAssertNil(LocalAccess.batch(b), b)
        }
        XCTAssertEqual(LocalAccess.batch("b1766800000000"), "b1766800000000")
        for i in ["-1", "200", "x", "", "9999999999999999999999"] { XCTAssertNil(LocalAccess.pageIndex(i), i) }
        XCTAssertEqual(LocalAccess.pageIndex("0"), 0)
        XCTAssertNil(LocalAccess.Request(header: ""))
        XCTAssertNil(LocalAccess.Request(header: "nonsense"))
    }
}
