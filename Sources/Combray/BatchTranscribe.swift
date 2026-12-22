import Foundation
import CombrayCore

/// `Combray --transcribe-batch <dir>`: runs the app's own transcription (same client, prompt, model
/// and sign-in) over every page image in <dir>, writing `<name>.combray.json` beside each. Pages that
/// already have a result are skipped, so it can be re-run. Used by the training tools to compare the
/// local model against what Combray itself produces. Never touches the archive.
func transcribeBatch(dir: URL) -> Never {
    let exts: Set<String> = ["jpg", "jpeg", "png", "heic"]
    let pages = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
        .filter { exts.contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    let todo = pages.filter { !FileManager.default.fileExists(atPath: out(for: $0).path) }
    print("Combray batch: \(pages.count) pages, \(todo.count) to transcribe"); fflush(stdout)
    guard Keychain.hasCredential() else { print("Not signed in to Claude in Combray."); exit(1) }

    let done = DispatchSemaphore(value: 0)
    Task.detached {
        let client = AnthropicClient()
        var finished = 0
        for start in stride(from: 0, to: todo.count, by: 4) {          // 4 pages at a time
            let slice = Array(todo[start..<min(start + 4, todo.count)])
            await withTaskGroup(of: (URL, String?).self) { group in
                for url in slice { group.addTask { await transcribeOne(url, client) } }
                for await (url, err) in group {
                    finished += 1
                    print("[\(finished)/\(todo.count)] \(url.lastPathComponent) \(err.map { "FAILED: \($0)" } ?? "ok")")
                    fflush(stdout)
                }
            }
        }
        done.signal()
    }
    done.wait()
    exit(0)
}

private func transcribeOne(_ url: URL, _ client: AnthropicClient) async -> (URL, String?) {
    do {
        let r = try await client.transcribe(imageURLs: [url])
        let json: [String: Any] = ["transcription": r.transcription, "title": r.title, "sender": r.sender,
                                   "recipients": r.recipients, "date": r.date.value,
                                   "uncertain": r.uncertain_spans.map(\.text)]
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted]).write(to: out(for: url))
        return (url, nil)
    } catch {
        return (url, error.localizedDescription)
    }
}

private func out(for page: URL) -> URL {
    page.deletingPathExtension().appendingPathExtension("combray.json")
}
