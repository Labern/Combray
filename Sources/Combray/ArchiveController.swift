import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CombrayCore

/// Which model transcribes. "Automatic" uses the best model your plan allows (Opus, falling back to
/// Sonnet if your account can't use Opus); the others force a choice. "On this Mac" is opt-in and
/// never calls Claude.
enum TranscriptionModel: String, CaseIterable, Identifiable {
    case auto, best, fast, onDevice
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatic"
        case .best: return "Best · Opus"
        case .fast: return "Fast · Sonnet"
        case .onDevice: return "On this Mac"
        }
    }
    var detail: String {
        switch self {
        case .auto: return "Opus on a paid plan, Sonnet otherwise"
        case .best: return "Highest quality (needs a paid plan)"
        case .fast: return "Quicker and cheaper, works on any plan"
        case .onDevice: return "Private and free, no Claude needed — less accurate on difficult handwriting"
        }
    }
    /// The model id to try first.
    var modelID: String {
        switch self {
        case .fast, .onDevice: return "claude-sonnet-4-6"
        case .auto, .best: return "claude-opus-4-8"
        }
    }
}

/// The app's controller (MVC): owns the archive + services, exposes observable state to the views,
/// and runs the actions (import, transcribe, edit, search). Kept deliberately "fat & simple."
@MainActor
final class ArchiveController: ObservableObject {
    let archive: Archive
    let images: ImageStore
    private let client = AnthropicClient()
    let capture = CaptureServer()

    // Collections
    @Published var letters: [Letter] = []
    @Published var people: [Person] = []
    @Published var years: [Int] = []
    /// letterId → display names of (sender, recipients-joined) for the sidebar rows.
    @Published var participantsByLetter: [String: (from: String?, to: String?)] = [:]

    // Current selection + its loaded detail
    @Published var selectedLetterID: String?
    @Published var focusedPersonID: String?
    @Published var pages: [Page] = []
    @Published var sender: Person?
    @Published var recipients: [Person] = []

    // Search
    @Published var searchText: String = ""
    @Published var hits: [SearchHit] = []
    /// Shows the AI "Find a specific letter" window.
    @Published var showFindLetter = false
    /// The letter shown in the centered "View full size" reading overlay (nil = hidden).
    @Published var fullSizeLetter: Letter?

    // Status
    @Published var busy: String?
    @Published var errorText: String?
    /// True while a transcription request is in flight — drives the spinning indicator.
    @Published var isTranscribing = false
    /// Briefly true right after a transcription completes — shows the "Transcribed!" confirmation.
    @Published var transcribedFlash = false
    @Published var hasAPIKey: Bool = Keychain.hasCredential()

    // iCloud Drive backup
    @Published var iCloudBusy = false
    @Published var iCloudStatus: String?
    @Published var autoTranscribe: Bool = (UserDefaults.standard.object(forKey: "autoTranscribe") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(autoTranscribe, forKey: "autoTranscribe") }
    }
    @Published var transcriptionModel: TranscriptionModel =
        TranscriptionModel(rawValue: UserDefaults.standard.string(forKey: "transcriptionModel") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(transcriptionModel.rawValue, forKey: "transcriptionModel") }
    }
    @Published var showSettings = false

    // Who the archive belongs to — sent as a short TEXT note with each transcription (no extra
    // images) so the model can attribute the owner's own documents in meta.suspected_writer.
    @Published var ownerName: String = UserDefaults.standard.string(forKey: "ownerName") ?? "Labern" {
        didSet { UserDefaults.standard.set(ownerName, forKey: "ownerName") }
    }
    @Published var ownerProfile: String =
        UserDefaults.standard.string(forKey: "ownerProfile") ?? ArchiveController.defaultOwnerProfile {
        didSet { UserDefaults.standard.set(ownerProfile, forKey: "ownerProfile") }
    }
    static let defaultOwnerProfile = "Anything in my distinctive style is mine — especially notes "
        + "about the PARADOX terminal aesthetic, ★★★★★ (five-star) ratings or reviews, monospace / "
        + "box-drawing layouts, or a squirrel 🐿️ signature."

    /// The owner context string sent to transcription/analysis, or nil if no name is set.
    var ownerContext: String? {
        let name = ownerName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let profile = ownerProfile.trimmingCharacters(in: .whitespaces)
        return profile.isEmpty ? "The archive owner is \(name)."
                               : "The archive owner is \(name). \(profile)"
    }

    // Adding letters
    @Published var showAddChoice = false

    // iPhone capture
    @Published var captureURL: String?
    @Published var showCapture = false
    /// True once a phone has opened the capture page — drives "Waiting for images on iPhone…".
    @Published var captureConnected = false
    /// True once images have been uploaded — drives "Images sent!" and the auto-close.
    @Published var captureSent = false
    /// When set, an iPhone capture appends its pages to this letter instead of making a new one.
    var addPagesTarget: String?
    /// Shows the "Add a page" chooser (iPhone · Mac · drag).
    @Published var showAddPageChoice = false

    // Sign in with Claude
    @Published var showSignIn = false
    @Published var signInBusy = false
    private var pkce: ClaudeAuth.PKCE?
    private let callbackServer = OAuthCallbackServer()
    private var signInRedirect = ""

    init() {
        // Move any old ~/Documents/Combray archive into the ungated Application Support location,
        // so macOS stops prompting for Documents access on every launch.
        ImageStore.migrateFromDocumentsIfNeeded()
        let store = ImageStore(root: ImageStore.defaultRoot())
        self.images = store
        do {
            let db = try AppDatabase.makeOnDisk(at: store.databaseURL)
            self.archive = Archive(db)
        } catch {
            fatalError("Could not open the Combray database: \(error)")
        }
        // Folders are the source of truth — rebuild any missing index rows from disk.
        try? archive.importFromFiles(Backup.scan(lettersDir: store.lettersDir))
        // People resolution: replay every past identity decision (people.json), fold the
        // deterministic duplicates, then let Claude resolve nicknames/relations in the background.
        peopleAliases = PeopleAliases.load(fromArchiveRoot: store.root)
        try? archive.mergeDuplicatePeople(ownerName: ownerName)
        tidyPeopleDeterministic()
        reload()
        Task { await resolvePeopleWithClaude() }

        capture.onURL = { [weak self] url in Task { @MainActor in self?.captureURL = url } }
        capture.onConnect = { [weak self] in Task { @MainActor in self?.captureConnected = true } }
        capture.onLetter = { [weak self] batch, urls in
            Task { @MainActor in
                guard let self else { return }
                self.captureSent = true                 // "Images sent!"
                self.scheduleCaptureClose()             // …then close the sheet after 3 seconds
                self.capture.setStatus(batch, urls.isEmpty ? "error" : "received")
                if self.replaceTarget != nil {                      // Replace this page
                    self.replaceTargetPage(with: urls)
                } else if let target = self.addPagesTarget {        // Add page(s) to this letter
                    self.addPagesTarget = nil
                    self.addPages(from: urls, toLetterId: target)
                } else {                                            // a brand-new letter
                    await self.importFromCapture(batch: batch, urls: urls)
                }
            }
        }
    }

    /// Writes the durable folder record (letter.json + transcription.txt) for a letter.
    private func backup(_ id: String) {
        try? archive.writeBackup(forLetterId: id, lettersDir: images.lettersDir)
    }

    // MARK: - iCloud Drive backup

    /// The user's iCloud Drive root (`~/Library/Mobile Documents/com~apple~CloudDocs`), or nil if
    /// iCloud Drive isn't set up on this Mac. No entitlement needed — this is the shared CloudDocs area.
    static var iCloudDriveRoot: URL? {
        let p = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return FileManager.default.fileExists(atPath: p.path) ? p : nil
    }

    var iCloudAvailable: Bool { Self.iCloudDriveRoot != nil }

    /// Copies the whole `Letters/` tree (images + letter.json — the source of truth) into
    /// `iCloud Drive/Combray/Letters/`. Non-destructive: the local archive is untouched and the
    /// SQLite index isn't copied (it's a disposable cache rebuilt from these folders).
    func backupToICloud() {
        guard let drive = Self.iCloudDriveRoot else {
            iCloudStatus = "iCloud Drive isn’t set up on this Mac."
            return
        }
        let srcLetters = images.lettersDir
        let destLetters = drive.appendingPathComponent("Combray/Letters", isDirectory: true)
        iCloudBusy = true
        iCloudStatus = "Backing up to iCloud…"
        Task.detached {
            let fm = FileManager.default
            var copied = 0
            var failure: String?
            do {
                try fm.createDirectory(at: destLetters, withIntermediateDirectories: true)
                let subs = (try? fm.contentsOfDirectory(at: srcLetters, includingPropertiesForKeys: nil)) ?? []
                for sub in subs where sub.hasDirectoryPath {
                    let target = destLetters.appendingPathComponent(sub.lastPathComponent)
                    if fm.fileExists(atPath: target.path) { try? fm.removeItem(at: target) }
                    try fm.copyItem(at: sub, to: target)
                    copied += 1
                }
            } catch { failure = error.localizedDescription }
            let done = copied
            await MainActor.run {
                self.iCloudBusy = false
                self.iCloudStatus = failure.map { "iCloud backup failed: \($0)" }
                    ?? "Backed up \(done) letter\(done == 1 ? "" : "s") to iCloud ✓"
            }
        }
    }

    var selectedLetter: Letter? {
        guard let id = selectedLetterID else { return nil }
        return letters.first { $0.id == id }
    }

    // MARK: - Questionable readings review

    /// Resolve one questionable reading: approve keeps the transcribed guess; deny replaces its
    /// first occurrence with "[illegible]". Either way it leaves the review queue, permanently.
    func resolveUncertain(index: Int, approve: Bool) {
        guard var letter = selectedLetter,
              var items = LetterFile.decodeUncertain(letter.uncertainSpans),
              items.indices.contains(index), items[index].status == "open" else { return }
        items[index].status = approve ? "approved" : "denied"
        if !approve {
            let needle = items[index].text
            if !needle.isEmpty, let r = letter.transcription.range(of: needle) {
                letter.transcription = letter.transcription.replacingCharacters(in: r, with: "[illegible]")
            }
        }
        letter.uncertainSpans = LetterFile.encodeUncertain(items)
        do {
            _ = try archive.save(letter)
            backup(letter.id)
            reload(); loadDetail()
        } catch { errorText = error.localizedDescription }
    }

    // MARK: - Read-aloud voicing enrichment (once per letter, cached in letter.json)

    private var speechEnrichmentAttempted: Set<String> = []

    /// Fetch Claude's context voicing judgements ("3/6" → "three and six") for a letter that has
    /// none yet — once, in the background; the result persists in the DB and letter.json.
    func ensureSpeechEnrichment(for letter: Letter) {
        guard letter.speechSubstitutions == nil,
              !letter.transcription.isEmpty,
              Keychain.hasCredential(),
              !speechEnrichmentAttempted.contains(letter.id) else { return }
        speechEnrichmentAttempted.insert(letter.id)
        Task {
            guard let subs = try? await client.speechSubstitutions(transcription: letter.transcription)
            else { return }
            let typed = subs.map { LetterFile.SpokenSub(original: $0.original, spoken: $0.spoken) }
            let json = LetterFile.encodeSpeechSubs(typed) ?? "[]"   // "[]" marks "checked, nothing needed"
            try? archive.saveSpeechSubstitutions(letterId: letter.id, json: json)
            backup(letter.id)
            reload()
            if selectedLetterID == letter.id { loadDetail() }
        }
    }

    // MARK: - People resolution (one entry per real person — canonical and final)

    /// Every identity decision ever made, persisted at the archive root (`people.json`) so it
    /// survives index rebuilds and applies to all future transcriptions.
    private var peopleAliases = PeopleAliases()

    /// Canonicalizes an incoming participant name: the alias store first (past decisions), then
    /// relation folding ("Mother" → "Mum"). Applied wherever names enter the archive.
    var nameResolver: (String) -> String {
        let aliases = peopleAliases
        return { name in
            aliases.canonical(for: name) ?? PeopleResolver.relationCanonical(name) ?? name
        }
    }

    /// The deterministic pass: case/spelling variants, relation terms, unambiguous first-name ⊂
    /// full-name — persisted into the alias store (so they are final) and folded in the index.
    func tidyPeopleDeterministic() {
        let names = ((try? archive.people()) ?? []).map(\.displayName)
        guard !names.isEmpty else { return }
        var merges = PeopleResolver.deterministicMerges(names: names, ownerName: ownerName)
        for n in names {                                     // replay stored decisions onto the index
            if let c = peopleAliases.canonical(for: n), c != n { merges[n] = c }
        }
        guard !merges.isEmpty else { return }
        for (a, c) in merges { peopleAliases.set(alias: a, canonical: c) }
        peopleAliases.save(toArchiveRoot: images.root)
        _ = try? archive.mergePeople(applying: merges)
    }

    /// The judgement pass: Claude reads the People catalog (with relationship hints from the
    /// letters) plus the owner profile, and resolves nicknames/endearments to real people and
    /// relations to the name the user searches by ("Mum"). Merges are persisted, then applied.
    func resolvePeopleWithClaude() async {
        guard Keychain.hasCredential() else { return }
        let currentPeople = (try? archive.people()) ?? []
        guard currentPeople.count > 1 else { return }
        // Only re-run when the set of people actually changed since the last resolved state.
        let fingerprint = currentPeople.map(\.displayName).sorted().joined(separator: "|")
        guard fingerprint != UserDefaults.standard.string(forKey: "peopleResolvedFingerprint") else { return }

        let parts = (try? archive.allParticipants()) ?? [:]
        let allLetters = (try? archive.allLetters()) ?? []
        let byId = Dictionary(uniqueKeysWithValues: allLetters.map { ($0.id, $0) })
        let catalog = currentPeople.map { person -> String in
            var count = 0
            var roles: Set<String> = []
            var hints: [String] = []
            for (lid, p) in parts {
                let isSender = p.sender == person.displayName
                let isRecipient = p.recipients.contains(person.displayName)
                guard isSender || isRecipient else { continue }
                count += 1
                if isSender { roles.insert("sender") }
                if isRecipient { roles.insert("recipient") }
                if hints.count < 2, let l = byId[lid] {
                    let h = [l.metaRelationship, l.metaSuspectedWriter].compactMap(\.self).joined(separator: "; ")
                    if !h.isEmpty { hints.append(h) }
                }
            }
            let hintText = hints.isEmpty ? "" : " — hints: \(hints.joined(separator: " | "))"
            return "\"\(person.displayName)\" — \(count) letter\(count == 1 ? "" : "s") — \(roles.sorted().joined(separator: "+"))\(hintText)"
        }.joined(separator: "\n")

        guard let proposed = try? await client.resolvePeople(catalog: catalog, ownerContext: ownerContext)
        else { return }
        let knownNorms = Set(currentPeople.map { PeopleResolver.normalize($0.displayName) })
        var merges: [String: String] = [:]
        for m in proposed where m.confidence != "low" {
            let aNorm = PeopleResolver.normalize(m.alias)
            let canonical = m.canonical.trimmingCharacters(in: .whitespaces)
            guard knownNorms.contains(aNorm), !canonical.isEmpty,
                  aNorm != PeopleResolver.normalize(canonical) || m.alias != canonical
            else { continue }
            merges[m.alias] = canonical
        }
        if !merges.isEmpty {
            for (a, c) in merges { peopleAliases.set(alias: a, canonical: c) }
            peopleAliases.save(toArchiveRoot: images.root)
            _ = try? archive.mergePeople(applying: merges)
            for id in ((try? archive.allLetters()) ?? []).map(\.id) { backup(id) }   // folders follow the index
            reload()
            if selectedLetterID != nil { loadDetail() }
        }
        let resolved = ((try? archive.people()) ?? []).map(\.displayName).sorted().joined(separator: "|")
        UserDefaults.standard.set(resolved, forKey: "peopleResolvedFingerprint")
    }

    func reload() {
        do {
            try? archive.mergeDuplicatePeople(ownerName: ownerName)
            letters = try archive.allLetters()
            people = try archive.people()
            years = try archive.years()
            let raw = (try? archive.allParticipants()) ?? [:]
            participantsByLetter = raw.mapValues {
                (from: $0.sender, to: $0.recipients.isEmpty ? nil : $0.recipients.joined(separator: ", "))
            }
        } catch { errorText = error.localizedDescription }
    }

    func select(_ id: String?) {
        selectedLetterID = id
        loadDetail()
    }

    /// Focus a letter in the detail pane (clearing any person focus).
    func showLetter(_ id: String) {
        focusedPersonID = nil
        select(id)
    }

    /// Focus a person (author) in the detail pane.
    func showPerson(_ id: String) {
        selectedLetterID = nil
        pages = []; sender = nil; recipients = []
        focusedPersonID = id
    }

    /// Return to the home (welcome) screen.
    func goHome() {
        selectedLetterID = nil
        focusedPersonID = nil
        pages = []; sender = nil; recipients = []
    }

    private func loadDetail() {
        guard let id = selectedLetterID else { pages = []; sender = nil; recipients = []; return }
        do {
            pages = try archive.pages(forLetterId: id)
            let parties = try archive.participants(forLetterId: id)
            sender = parties.sender
            recipients = parties.recipients
        } catch { errorText = error.localizedDescription }
    }

    // MARK: - Import

    /// Imports image files as a new letter, then kicks off transcription.
    func importLetter(from urls: [URL]) {
        do {
            var letter = Letter()
            letter.number = (try? archive.nextLetterNumber()) ?? 1
            letter = try archive.save(letter)
            let n = letter.number
            let newPages = urls.enumerated().compactMap { pair in
                try? images.importImage(from: pair.element, letterId: letter.id, letterNumber: n, index: pair.offset)
            }
            try archive.setPages(newPages, forLetterId: letter.id)
            reload()
            select(letter.id)
            backup(letter.id)
            if autoTranscribe { Task { await transcribe(letterId: letter.id) } }
        } catch { errorText = error.localizedDescription }
    }

    // MARK: - Transcription

    func transcribeSelected() async {
        guard let id = selectedLetterID else { return }
        await transcribe(letterId: id)
    }

    func transcribe(letterId: String) async {
        let onDevice = transcriptionModel == .onDevice
        guard onDevice || Keychain.hasCredential() else {
            errorText = "Sign in to Claude first (or add an API key in Settings)."
            return
        }
        let pageList = (try? archive.pages(forLetterId: letterId)) ?? []
        let urls = pageList.map { images.url(for: $0) }
        guard !urls.isEmpty else { errorText = "This letter has no page images."; return }

        busy = "Reading the handwriting…"
        isTranscribing = true
        defer { busy = nil; isTranscribing = false }
        do {
            let result = onDevice
                ? try await OnDeviceTranscriber().transcribe(imageURLs: urls)
                : try await transcribeWithFallback(urls)
            _ = try archive.applyTranscription(result, toLetterId: letterId, resolver: nameResolver)
            tidyPeopleDeterministic()
            backup(letterId)
            reload()
            if selectedLetterID == letterId { loadDetail() }
            flashTranscribed()
            Task { await resolvePeopleWithClaude() }   // nicknames/relations, in the background
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// Runs transcription with the chosen model. In "Automatic" mode, if Opus is rejected because the
    /// account isn't on a paid plan, it transparently retries with Sonnet.
    private func transcribeWithFallback(_ urls: [URL]) async throws -> TranscriptionResult {
        let primary = transcriptionModel.modelID
        let owner = ownerContext
        do {
            return try await client.transcribe(imageURLs: urls, ownerContext: owner, model: primary)
        } catch let AnthropicError.http(status, msg)
                    where transcriptionModel == .auto && primary == "claude-opus-4-8"
                    && Self.looksLikePlanLimit(status, msg) {
            busy = "Switching to Sonnet for your plan…"
            return try await client.transcribe(imageURLs: urls, ownerContext: owner, model: "claude-sonnet-4-6")
        }
    }

    /// Heuristic: does this API error look like "your plan can't use this model"?
    static func looksLikePlanLimit(_ status: Int, _ msg: String) -> Bool {
        if status == 403 || status == 404 { return true }
        let m = msg.lowercased()
        return (status == 400 || status == 429)
            && (m.contains("model") || m.contains("not available") || m.contains("permission")
                || m.contains("access") || m.contains("plan") || m.contains("tier")
                || m.contains("not allowed") || m.contains("upgrade"))
    }

    // MARK: - Ask about the transcription (chat)

    /// Sends the running chat history to the model and returns its reply plus an optional proposed
    /// revision of the transcription. Uses the selected letter's transcription as context; falls
    /// back to Sonnet on a plan limit (like transcription). Returns nil + sets errorText on failure.
    func askAboutTranscription(_ history: [(role: String, text: String)]) async -> AskResult? {
        guard let letter = selectedLetter else { return nil }
        guard Keychain.hasCredential() else {
            errorText = "Sign in to Claude first (or add an API key in Settings)."
            return nil
        }
        // Attach the letter's page photographs so questions can be answered from the actual
        // handwriting ("what does that squiggle after 'dearest' say?"), not just the text.
        let pageURLs = ((try? archive.pages(forLetterId: letter.id)) ?? []).map { images.url(for: $0) }
        do {
            return try await askWithFallback(transcription: letter.transcription, history: history,
                                             imageURLs: pageURLs)
        } catch {
            errorText = error.localizedDescription
            return nil
        }
    }

    private func askWithFallback(transcription: String,
                                 history: [(role: String, text: String)],
                                 imageURLs: [URL] = []) async throws -> AskResult {
        let primary = transcriptionModel.modelID
        do {
            return try await client.ask(transcription: transcription, history: history,
                                        imageURLs: imageURLs, model: primary)
        } catch let AnthropicError.http(status, msg)
                    where transcriptionModel == .auto && primary == "claude-opus-4-8"
                    && Self.looksLikePlanLimit(status, msg) {
            return try await client.ask(transcription: transcription, history: history,
                                        imageURLs: imageURLs, model: "claude-sonnet-4-6")
        }
    }

    // MARK: - Account

    /// A human description of the connected Claude account (for Settings).
    var accountSummary: String {
        guard let cred = Keychain.credential() else { return "Not connected" }
        return cred.kind == .oauth ? "Connected with your Claude account" : "Connected with an API key"
    }

    /// Disconnects the current account so a different one can be connected.
    func disconnect() {
        Keychain.clear()
        hasAPIKey = Keychain.hasCredential()
    }

    // MARK: - Web viewer

    private lazy var webServer = WebServer(archive: archive, images: images)
    @Published var webURL: String?
    @Published var webLanURL: String?

    /// Starts the local web viewer (once) and opens the archive in the default browser.
    func showOnWeb() {
        webServer.start()
        webURL = webServer.localURL
        webLanURL = webServer.lanURL
        if let u = URL(string: webServer.localURL) { NSWorkspace.shared.open(u) }
    }

    /// Shows the transient "Transcribed!" confirmation for a couple of seconds after a successful run.
    private func flashTranscribed() {
        withAnimation { transcribedFlash = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            withAnimation { self?.transcribedFlash = false }
        }
    }

    // MARK: - Pinning & row actions

    static let maxPins = 3
    var pinnedCount: Int { letters.filter(\.pinned).count }

    /// Pin / unpin a letter. At most `maxPins` (3) may be pinned across the whole archive.
    func togglePin(_ letter: Letter) {
        var l = letter
        if !l.pinned && pinnedCount >= Self.maxPins {
            errorText = "You can pin up to \(Self.maxPins) letters — unpin one first."
            return
        }
        l.pinned.toggle()
        update(l)
    }

    /// Copies a letter's transcription to the clipboard.
    func copyTranscription(_ letter: Letter) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(letter.transcription, forType: .string)
    }

    /// Reveals the letter's source folder (images + letter.json) in Finder.
    func revealInFinder(_ letter: Letter) {
        let folder = images.lettersDir.appendingPathComponent("\(letter.number)", isDirectory: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    /// Removes a letter from the index and moves its source folder to the Trash (recoverable).
    func deleteLetter(_ letter: Letter) {
        let folder = images.lettersDir.appendingPathComponent("\(letter.number)", isDirectory: true)
        do {
            try archive.deleteLetter(id: letter.id)
            try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
            if selectedLetterID == letter.id { goHome() }
            reload()
        } catch { errorText = error.localizedDescription }
    }

    // MARK: - Page editing + delete confirmations

    /// A letter awaiting an "Are you sure?" confirmation before deletion (set by the sidebar menu).
    @Published var pendingDeleteLetter: Letter?
    /// A page image awaiting an "Are you sure?" confirmation before deletion (set by the image menu).
    @Published var pendingDeletePage: Page?

    /// Removes one page image (its file + record), reindexes the rest, updates the folder backup.
    func deletePage(_ page: Page) {
        try? FileManager.default.removeItem(at: images.url(for: page))
        var remaining = ((try? archive.pages(forLetterId: page.letterId)) ?? []).filter { $0.id != page.id }
        for i in remaining.indices { remaining[i].pageIndex = i }
        try? archive.setPages(remaining, forLetterId: page.letterId)
        backup(page.letterId)
        if selectedLetterID == page.letterId { loadDetail() }
    }

    /// Appends new page images to the END of the selected letter (the "＋ Add page" button / drop).
    /// Imported losslessly; indices stay contiguous; the folder backup is rewritten so the change is
    /// durable and every prior app version still opens the exact same archive (no schema change).
    func addPages(from urls: [URL], toLetterId: String? = nil) {
        guard let id = toLetterId ?? selectedLetterID,
              let letter = letters.first(where: { $0.id == id }) else { return }
        let n = letter.number
        var pages = (try? archive.pages(forLetterId: id)) ?? []
        for url in urls {
            let slot = freePageIndex(letterNumber: n, startingAt: pages.count)
            guard let page = try? images.importImage(from: url, letterId: id, letterNumber: n, index: slot)
            else { continue }
            pages.append(page)
        }
        for i in pages.indices { pages[i].pageIndex = i }   // keep display order contiguous
        try? archive.setPages(pages, forLetterId: id)
        backup(id)
        if selectedLetterID == id { loadDetail() }
    }

    /// Opens a multi-select file picker and appends the chosen images as new pages of this letter.
    func addPagesWithPicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.message = "Choose photo(s) to add as new pages of this letter, in order."
        if panel.runModal() == .OK, !panel.urls.isEmpty { addPages(from: panel.urls) }
    }

    // MARK: - Add a page (iPhone · Mac · drag)

    /// Opens the "Add a page" chooser for the selected letter.
    func beginAddPage() { showAddPageChoice = true }

    /// Chooser → "Take a photo with iPhone": the upload appends to the current letter (routed in
    /// `capture.onLetter`). The short delay lets the chooser dismiss before the capture sheet shows.
    func beginAddPageCapture() {
        addPagesTarget = selectedLetterID
        showAddPageChoice = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            startCapture()
        }
    }

    /// Chooser → "Choose a photo from this Mac".
    func addPagesWithPickerFromChooser() {
        showAddPageChoice = false
        addPagesWithPicker()
    }

    /// Chooser → dropped image files.
    func addPagesFromChooser(_ urls: [URL]) {
        showAddPageChoice = false
        addPages(from: urls)
    }

    /// Cancels the "Add a page" chooser, changing nothing.
    func cancelAddPage() { showAddPageChoice = false }

    /// Lowest page index ≥ `start` whose `letter_<n>_page_<i+1>.*` filename is free on disk, so an
    /// appended page can never clobber a file left behind by an earlier delete or replace.
    private func freePageIndex(letterNumber n: Int, startingAt start: Int) -> Int {
        let dir = images.lettersDir.appendingPathComponent("\(n)", isDirectory: true)
        let taken = Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .map { ($0 as NSString).deletingPathExtension })
        var i = max(0, start)
        while taken.contains("letter_\(n)_page_\(i + 1)") { i += 1 }
        return i
    }

    /// Replaces one page's image with a new file (keeping its position in the letter), rewriting the
    /// folder backup. Imports to a free filename slot first so it can never clobber another page's
    /// file, then removes the old image — same source-of-truth model, fully backward-compatible.
    func replacePage(_ page: Page, with url: URL) {
        guard let letter = letters.first(where: { $0.id == page.letterId }) else { return }
        let oldFile = images.url(for: page)
        let slot = freePageIndex(letterNumber: letter.number, startingAt: 0)
        guard let newPage = try? images.importImage(from: url, letterId: page.letterId,
                                                     letterNumber: letter.number, index: slot) else { return }
        if newPage.imagePath != page.imagePath { try? FileManager.default.removeItem(at: oldFile) }
        var pages = (try? archive.pages(forLetterId: page.letterId)) ?? []
        if let i = pages.firstIndex(where: { $0.id == page.id }) {
            pages[i].imagePath = newPage.imagePath
            pages[i].width = newPage.width
            pages[i].height = newPage.height
        }
        try? archive.setPages(pages, forLetterId: page.letterId)
        backup(page.letterId)
        if selectedLetterID == page.letterId { loadDetail() }
    }

    /// Opens a file picker and replaces one page's image with the chosen file.
    func replacePageWithPicker(_ page: Page) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        replacePage(page, with: url)
    }

    // MARK: - Replace a page (iPhone · Mac · drag)

    /// The page the "Replace" chooser is currently targeting (nil when not replacing).
    @Published var replaceTarget: Page?
    /// Shows the "Replace this page" chooser — iPhone · Mac · drag.
    @Published var showReplaceChoice = false

    /// Opens the chooser to replace `page` (the page's Replace button / right-click menu).
    func beginReplace(_ page: Page) {
        replaceTarget = page
        showReplaceChoice = true
    }

    /// Replaces the targeted page with the first of `urls` (a drag-drop or an iPhone upload), then
    /// dismisses the chooser and clears the target.
    func replaceTargetPage(with urls: [URL]) {
        showReplaceChoice = false
        defer { replaceTarget = nil }
        guard let page = replaceTarget, let url = urls.first else { return }
        replacePage(page, with: url)
    }

    /// Chooser → "Choose a photo from this Mac".
    func replaceTargetWithPicker() {
        showReplaceChoice = false
        guard let page = replaceTarget else { return }
        replaceTarget = nil
        replacePageWithPicker(page)
    }

    /// Chooser → "Take a photo with iPhone": shows the QR capture sheet; the upload replaces the
    /// target page (routed in `capture.onLetter`). `replaceTarget` stays set until the upload lands.
    /// The short delay lets the chooser sheet finish dismissing before the capture sheet presents.
    func beginReplaceCapture() {
        showReplaceChoice = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            startCapture()
        }
    }

    /// Cancels the replace chooser, changing nothing.
    func cancelReplace() {
        replaceTarget = nil
        showReplaceChoice = false
    }

    // MARK: - Editing

    func saveTranscription(_ text: String) {
        guard var letter = selectedLetter else { return }
        letter.transcription = text
        update(letter)
        Task { await refreshMetadata(forLetterId: letter.id, transcription: text) }
    }

    /// After a transcription is edited or an Ask correction is accepted, re-read the new text (text
    /// only — no images) and refresh the summary, meta, suspected writer and quotes so they stay in
    /// step. The transcription, title, date, participants, document type and handwriting guess are
    /// left untouched. Silently does nothing if not signed in or the text is empty.
    func refreshMetadata(forLetterId id: String, transcription: String) async {
        guard Keychain.hasCredential(),
              !transcription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        busy = "Updating summary & details…"
        defer { busy = nil }
        do {
            let result = try await client.analyzeText(transcription: transcription,
                                                      ownerContext: ownerContext,
                                                      model: transcriptionModel.modelID)
            try archive.applyMetadata(result, toLetterId: id)
            backup(id)
            reload()
            if selectedLetterID == id { loadDetail() }
        } catch {
            errorText = "Couldn’t refresh the summary: \(error.localizedDescription)"
        }
    }

    func update(_ letter: Letter) {
        do {
            _ = try archive.save(letter)
            backup(letter.id)
            reload()
            if selectedLetterID == letter.id { loadDetail() }
        } catch { errorText = error.localizedDescription }
    }

    /// Updates the selected letter's sender/recipients (by name), creating people as needed.
    func updateParticipants(sender: String?, recipients: [String]) {
        guard let id = selectedLetterID else { return }
        let s = (sender?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 }
        let r = recipients.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        do {
            try archive.setParticipants(letterId: id, sender: s, recipients: r, resolver: nameResolver)
            backup(id)
            reload(); loadDetail()
        } catch { errorText = error.localizedDescription }
    }

    /// Updates the selected letter's date (manual edit).
    func updateDate(_ value: String) {
        guard var letter = selectedLetter else { return }
        let v = value.trimmingCharacters(in: .whitespaces)
        letter.dateValue = v.isEmpty ? nil : v
        letter.dateYear = Int(v.prefix(4)).flatMap { (1000...9999).contains($0) ? $0 : nil }
        if !v.isEmpty { letter.dateSource = .manual }
        update(letter)
    }

    func deleteLetter(_ id: String) {
        do {
            try archive.deleteLetter(id: id)
            if selectedLetterID == id { select(nil) }
            reload()
        } catch { errorText = error.localizedDescription }
    }

    // MARK: - Search

    func runSearch() {
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { hits = []; return }
        hits = (try? archive.search(searchText)) ?? []
    }

    /// Intelligent "find a letter" search over the whole archive (by kind, theme, period, writer, or
    /// a pair). Returns the matched letters with a one-line reason each. Text only — no images.
    func findLetters(_ query: String) async -> [(letter: Letter, reason: String)] {
        guard Keychain.hasCredential(),
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !letters.isEmpty else { return [] }
        let catalog = letters.map(letterCatalogLine).joined(separator: "\n")
        do {
            let matches = try await client.findLetters(query: query, catalog: catalog,
                                                       model: transcriptionModel.modelID)
            let byId = Dictionary(letters.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            return matches.compactMap { m in byId[m.id].map { (letter: $0, reason: m.reason) } }
        } catch {
            errorText = error.localizedDescription
            return []
        }
    }

    /// One catalog line for a letter: `[id] "title" — date — from X to Y — type — summary`.
    private func letterCatalogLine(_ l: Letter) -> String {
        let parts = participantsByLetter[l.id]
        let from = parts?.from ?? "?"
        let to = parts?.to ?? "?"
        let date = l.dateValue ?? "undated"
        let type = l.documentType ?? "document"
        let summary = (l.summary ?? "").replacingOccurrences(of: "\n", with: " ")
        return "[\(l.id)] \"\(l.title ?? "Untitled")\" — \(date) — from \(from) to \(to) — \(type) — \(summary)"
    }

    // MARK: - People & chat

    func letters(forPerson id: String) -> [Letter] {
        (try? archive.letters(forPersonId: id)) ?? []
    }
    func correspondents(of id: String) -> [Person] {
        (try? archive.correspondents(ofPersonId: id)) ?? []
    }
    func correspondence(forLetter id: String) -> [Letter] {
        (try? archive.correspondence(forLetterId: id)) ?? []
    }
    func sender(ofLetter id: String) -> Person? {
        (try? archive.participants(forLetterId: id))?.sender
    }

    // MARK: - API key

    func saveAPIKey(_ key: String) {
        Keychain.setAPIKey(key.trimmingCharacters(in: .whitespacesAndNewlines))
        hasAPIKey = Keychain.hasCredential()
    }

    func startSignIn() {
        let p = ClaudeAuth.makePKCE()
        pkce = p
        let redirect = ClaudeAuth.loopbackRedirect(port: callbackServer.port)
        signInRedirect = redirect
        callbackServer.onCode = { [weak self] code, _ in
            Task { @MainActor in
                self?.callbackServer.stop()
                await self?.completeSignIn(code: code)
            }
        }
        callbackServer.start()
        signInBusy = true
        NSWorkspace.shared.open(ClaudeAuth.authorizeURL(p, redirectURI: redirect))
        showSignIn = true
    }

    func completeSignIn(code: String) async {
        guard let p = pkce else { return }
        signInBusy = true
        defer { signInBusy = false }
        do {
            let tokens = try await ClaudeAuth.exchange(code: code, pkce: p, redirectURI: signInRedirect)
            Keychain.save(StoredCredential(kind: .oauth, accessToken: tokens.accessToken,
                                           refreshToken: tokens.refreshToken, expiresAt: tokens.expiresAt))
            hasAPIKey = Keychain.hasCredential()
            showSignIn = false
        } catch {
            errorText = error.localizedDescription
        }
    }

    func cancelSignIn() {
        callbackServer.stop()
        signInBusy = false
        showSignIn = false
    }

    // MARK: - Import panel

    /// Opens a file picker for letter pages, then imports + transcribes them.
    func pickAndImport() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        panel.message = "Choose the photographed page(s) of one letter, in order."
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            importLetter(from: panel.urls)
        }
    }

    func startCapture() {
        captureURL = nil; captureConnected = false; captureSent = false
        capture.start(); showCapture = true
    }
    /// Closes the capture sheet. Also clears any pending replace/add target, so a cancelled
    /// "Replace via iPhone" / "Add page via iPhone" can't leak into the next capture.
    func stopCapture() {
        capture.stop(); showCapture = false; replaceTarget = nil; addPagesTarget = nil
    }
    /// After images arrive, leave "Images sent!" on screen briefly, then close the sheet.
    private func scheduleCaptureClose() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.captureSent else { return }
            self.stopCapture()
        }
    }

    /// Imports a captured batch and reports progress back to the phone via the capture server.
    func importFromCapture(batch: String, urls: [URL]) async {
        do {
            var letter = Letter()
            letter.number = (try? archive.nextLetterNumber()) ?? 1
            letter = try archive.save(letter)
            let n = letter.number
            let pages = urls.enumerated().compactMap {
                try? images.importImage(from: $0.element, letterId: letter.id, letterNumber: n, index: $0.offset)
            }
            try archive.setPages(pages, forLetterId: letter.id)
            reload(); select(letter.id); backup(letter.id)
            if autoTranscribe {
                capture.setStatus(batch, "transcribing")
                await transcribe(letterId: letter.id)
                let ok = (try? archive.letter(id: letter.id))?.transcription.isEmpty == false
                capture.setStatus(batch, ok ? "done" : "error")
            } else {
                capture.setStatus(batch, "saved")
            }
        } catch {
            capture.setStatus(batch, "error")
            errorText = error.localizedDescription
        }
    }

    // MARK: - Export & share

    /// One-click export of the transcription to a .docx file.
    func exportDOCX(_ letter: Letter) {
        let parties = try? archive.participants(forLetterId: letter.id)
        let sender = parties?.sender?.displayName
        let recipients = parties?.recipients.map(\.displayName) ?? []

        // Name the file after what the document actually is (the type-aware title), e.g.
        // "Postcard_from_Venice.docx" — falling back to a systematic name if there's no title.
        let datePart = letter.dateValue ?? "undated"
        let titled = letter.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (titled?.isEmpty == false) ? titled! : "letter_\(letter.number)_\(datePart)_\(sender ?? "unknown")"
        let suggested = Self.safeFilename(base) + ".docx"

        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggested
        panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        // Mirror how it reads in the app: letters/written docs in a beautiful serif, reflowed into
        // paragraphs; screenshots / code verbatim in a monospaced face.
        let layoutSignificant = TextReflow.isLayoutSignificant(
            documentType: letter.documentType, title: letter.title, transcription: letter.transcription)

        let doc = NSMutableAttributedString()
        if let title = letter.title {
            let titleFont = layoutSignificant ? NSFont.boldSystemFont(ofSize: 17)
                                              : Self.exportSerif(20, bold: true)
            doc.append(NSAttributedString(string: title + "\n", attributes: [.font: titleFont]))
        }
        var meta: [String] = []
        if let sender { meta.append("From: \(sender)") }
        if !recipients.isEmpty { meta.append("To: \(recipients.joined(separator: ", "))") }
        if let date = letter.dateValue { meta.append("Date: \(date)") }
        if !meta.isEmpty {
            doc.append(NSAttributedString(string: meta.joined(separator: "\n") + "\n\n",
                attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
        }

        let bodyText = layoutSignificant
            ? letter.transcription
            : TextReflow.paragraphs(letter.transcription).joined(separator: "\n\n")
        let bodyFont = layoutSignificant
            ? (NSFont(name: "Menlo", size: 12) ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular))
            : Self.exportSerif(14, bold: false)
        let bodyStyle = NSMutableParagraphStyle()
        if !layoutSignificant { bodyStyle.lineSpacing = 4; bodyStyle.paragraphSpacing = 9 }
        doc.append(NSAttributedString(string: bodyText,
            attributes: [.font: bodyFont, .paragraphStyle: bodyStyle]))

        do {
            let data = try doc.data(
                from: NSRange(location: 0, length: doc.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
            try data.write(to: url)
        } catch {
            errorText = "Export failed: \(error.localizedDescription)"
        }
    }

    /// Opens a Gmail compose tab (in Google Chrome) pre-filled with the letter's details + transcription.
    func shareViaGmail(_ letter: Letter) {
        let parties = try? archive.participants(forLetterId: letter.id)
        var header: [String] = []
        if let sender = parties?.sender?.displayName { header.append("From: \(sender)") }
        let recipients = parties?.recipients.map(\.displayName) ?? []
        if !recipients.isEmpty { header.append("To: \(recipients.joined(separator: ", "))") }
        if let date = letter.dateValue { header.append("Date: \(date)") }
        let headerText = header.isEmpty ? "" : header.joined(separator: "\n") + "\n\n"
        let full = headerText + letter.transcription

        // Gmail's compose URL 400s when the ?body= value is long. Inline short letters directly;
        // for long ones, copy the full text to the clipboard and prompt a paste so nothing is lost.
        let body: String
        if full.count <= 1200 {
            body = full
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(full, forType: .string)
            body = headerText + "(This letter is long, so the full text was copied to your clipboard — press ⌘V to paste it in.)"
        }

        var comps = URLComponents(string: "https://mail.google.com/mail/")!
        comps.queryItems = [
            URLQueryItem(name: "view", value: "cm"),
            URLQueryItem(name: "fs", value: "1"),
            URLQueryItem(name: "su", value: letter.title ?? "Letter \(letter.number)"),
            URLQueryItem(name: "body", value: body)
        ]
        guard let url = comps.url else { return }
        let chrome = URL(fileURLWithPath: "/Applications/Google Chrome.app")
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: config) { _, error in
            if error != nil { NSWorkspace.shared.open(url) }  // fall back to default browser
        }
    }

    /// Hoefler Text (the on-screen letter face) for .docx export — bold optional, system fallback.
    static func exportSerif(_ size: CGFloat, bold: Bool) -> NSFont {
        let base = NSFont(name: "Hoefler Text", size: size) ?? NSFont.systemFont(ofSize: size)
        return bold ? NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask) : base
    }

    static func safeFilename(_ s: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        return s.components(separatedBy: invalid).joined().replacingOccurrences(of: " ", with: "_")
    }
}

/// Headless `--serve` mode: run only the capture server (no GUI) so the upload → letter pipeline
/// can be exercised with curl from a terminal.
func runCaptureServerHeadless() -> Never {
    let images = ImageStore(root: ImageStore.defaultRoot())
    let db = try! AppDatabase.makeOnDisk(at: images.databaseURL)
    let archive = Archive(db)
    let server = CaptureServer()
    server.onURL = { url in print("CAPTURE_URL", url ?? "nil") }
    server.onLetter = { _, urls in
        do {
            var letter = Letter()
            letter.number = (try? archive.nextLetterNumber()) ?? 1
            letter = try archive.save(letter)
            let pages = urls.enumerated().compactMap {
                try? images.importImage(from: $0.element, letterId: letter.id,
                                        letterNumber: letter.number, index: $0.offset)
            }
            try archive.setPages(pages, forLetterId: letter.id)
            try archive.writeBackup(forLetterId: letter.id, lettersDir: images.lettersDir)
            print("IMPORTED letter", letter.number, "pages", pages.count)
        } catch { print("import error", error) }
    }
    server.start()
    RunLoop.main.run()
    fatalError("unreachable")
}

/// Headless `--web` mode: serve only the read-only web viewer (no GUI) so it can be curl-tested.
func runWebServerHeadless() -> Never {
    let images = ImageStore(root: ImageStore.defaultRoot())
    let db = try! AppDatabase.makeOnDisk(at: images.databaseURL)
    let archive = Archive(db)
    try? archive.importFromFiles(Backup.scan(lettersDir: images.lettersDir))
    let server = WebServer(archive: archive, images: images)
    server.start()
    print("WEB", server.localURL)
    RunLoop.main.run()
    fatalError("unreachable")
}
