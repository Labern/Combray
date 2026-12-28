import Foundation

/// Who may use the pages Combray serves on this Mac, and which files those pages may give out.
/// Letters are private: without the key in the address Combray shows, nothing is served.
public struct LocalAccess: Sendable {
    public let key: String

    public init() {
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")   // none that look alike: it may be typed on a phone
        var random = SystemRandomNumberGenerator()
        key = String((0..<10).map { _ in letters.randomElement(using: &random)! })
    }

    public init(key: String) { self.key = key }

    /// The parts of an HTTP request that decide whether it is answered.
    public struct Request: Sendable {
        public let method: String
        public let path: String
        public let query: [String: String]
        public let headers: [String: String]

        public init?(header: String) {
            var lines = header.components(separatedBy: "\r\n")
            let first = lines.removeFirst().split(separator: " ")
            guard first.count == 3, first[2].hasPrefix("HTTP/1") else { return nil }
            let target = first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            var query: [String: String] = [:]
            if target.count == 2 {
                for pair in target[1].split(separator: "&") {
                    let kv = pair.split(separator: "=", maxSplits: 1)
                    if kv.count == 2 { query[String(kv[0])] = String(kv[1]).removingPercentEncoding }
                }
            }
            var headers: [String: String] = [:]
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] =
                    line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            self.method = String(first[0])
            self.path = String(target[0])
            self.query = query
            self.headers = headers
        }
    }

    /// The key is in the address.
    public func hasKey(_ r: Request) -> Bool { matches(r.query["k"]) }

    /// The key is in the cookie given out by an earlier visit with the key in the address.
    public func hasCookie(_ r: Request) -> Bool {
        (r.headers["cookie"] ?? "").split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .contains { $0.hasPrefix("combray=") && matches(String($0.dropFirst("combray=".count))) }
    }

    /// Compares every character, so the time taken says nothing about how much of a guess was right.
    private func matches(_ guess: String?) -> Bool {
        guard let guess else { return false }
        let a = Array(guess.utf8), b = Array(key.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// True only when the request asks for this Mac by an address of its own. A website can point its
    /// own name at this Mac to read what is here, but it cannot hide the name it asked for.
    public static func isAddressedHere(_ r: Request, names: [String]) -> Bool {
        guard let host = r.headers["host"]?.lowercased() else { return false }
        return names.contains { $0.lowercased() == host }
    }

    /// A page photograph inside `lettersDir`, or nil: never the sign-in, the database, or a link leading out.
    public static func photo(_ relativePath: String, lettersDir: URL) -> URL? {
        let types = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "gif", "webp", "bmp"]
        guard !relativePath.contains("\0"),
              types.contains((relativePath as NSString).pathExtension.lowercased()) else { return nil }
        let folder = lettersDir.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let file = lettersDir.deletingLastPathComponent().appendingPathComponent(relativePath)
            .resolvingSymlinksInPath().standardizedFileURL
        var isFolder: ObjCBool = false
        guard file.path.hasPrefix(folder),
              types.contains(file.pathExtension.lowercased()),
              FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder),
              !isFolder.boolValue else { return nil }
        return file
    }

    /// A batch name becomes a folder name, so it is plain letters and digits and can't lead elsewhere.
    public static func batch(_ name: String?) -> String? {
        guard let name, (1...40).contains(name.count),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return name
    }

    /// The page's place in the letter.
    public static func pageIndex(_ s: String?) -> Int? {
        guard let s, let i = Int(s), (0..<200).contains(i) else { return nil }
        return i
    }
}
