import SwiftUI
import AppKit
import CoreImage
import UniformTypeIdentifiers
import CombrayCore

// MARK: - Detail container

struct DetailContainer: View {
    @EnvironmentObject var c: ArchiveController
    var body: some View {
        Group {
            if let letter = c.selectedLetter {
                LetterDetailView(letter: letter)
            } else if let pid = c.focusedPersonID, let person = c.people.first(where: { $0.id == pid }) {
                PersonDetailView(person: person)
            } else {
                ExplainerView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }
}

// MARK: - Explainer (right pane, default)

struct ExplainerView: View {
    @EnvironmentObject var c: ArchiveController
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 0)
            MadeleineIcon().frame(width: 150, height: 120)
            VStack(spacing: 10) {
                Text("Combray").font(Theme.wordmark)
                Text("One bite of the madeleine brings it all back.")
                    .font(Theme.sans(20)).italic().foregroundStyle(Theme.faint)
            }
            Button { c.startCapture() } label: { Label("Take photos with iPhone", systemImage: "iphone") }
                .buttonStyle(BigButtonStyle())
                .tip("Scan pages with your iPhone via a QR code.")
                .padding(.top, 4)
            Button { c.pickAndImport() } label: {
                Label("Choose photos from this Mac", systemImage: "photo.on.rectangle")
                    .lineLimit(1).fixedSize()
            }
            .buttonStyle(BigButtonStyle(filled: false))
            .tip("Pick page images from this Mac.")
            Text("or drag photos of a letter here")
                .font(Theme.small).foregroundStyle(Theme.faint)
            if !c.hasAPIKey {
                Button { c.startSignIn() } label: {
                    Label("Sign in with Claude", systemImage: "person.crop.circle")
                }
                .buttonStyle(BigButtonStyle(filled: false))
                .tip("Optional: letters are read on this Mac. Connect Claude for the most accurate readings.")
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(dropping ? Theme.accent.opacity(0.06) : Theme.bg)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 24)
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [10]))
                    .padding(28)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            loadDroppedURLs(providers) { urls in if !urls.isEmpty { c.importLetter(from: urls) } }
            return true
        }
    }
}

// MARK: - Letter detail (side-by-side)

struct LetterDetailView: View {
    @EnvironmentObject var c: ArchiveController
    let letter: Letter
    @State private var draft: String = ""
    @State private var isEditing = false
    @State private var showChat = false
    @State private var showAsk = false
    @State private var copied = false
    @State private var titleText = ""
    @State private var fromText = ""
    @State private var toText = ""
    @State private var dateText = ""
    @State private var paneWidth: CGFloat = 0
    @State private var droppingPage = false
    @StateObject private var speech = SpeechController()
    @FocusState private var focus: MetaField?
    enum MetaField { case title, from, to, date }

    /// When the transcription pane is narrow, rows of fields/buttons stack vertically (responsive).
    private var stacked: Bool { paneWidth > 0 && paneWidth < 560 }
    /// Keep the action buttons HORIZONTAL; only stack them when the pane is genuinely tiny.
    /// (Labels shrink-to-fit via BigButtonStyle's minimumScaleFactor so the row stays clean.)
    private var actionsStacked: Bool { paneWidth > 0 && paneWidth < 340 }

    /// The text the reader speaks — flowed for letters (so the read-aloud highlight ranges line up
    /// with the on-screen view), raw for screenshots/code.
    private var readableText: String {
        TextReflow.isLayoutSignificant(documentType: letter.documentType, title: letter.title,
                                       transcription: letter.transcription)
            ? letter.transcription : TranscriptionText.flowed(letter.transcription)
    }
    private func configureSpeech() {
        let subs = LetterFile.decodeSpeechSubs(letter.speechSubstitutions)?
            .map { (original: $0.original, spoken: $0.spoken) } ?? []
        speech.configure(text: readableText, gender: letter.metaHandwriting, substitutions: subs)
        c.ensureSpeechEnrichment(for: letter)
    }

    var body: some View {
        HSplitView {
            pages.frame(minWidth: 220)
            transcript.frame(minWidth: 300)
        }
        .onAppear { syncFields(); configureSpeech() }
        .onDisappear { speech.stop() }
        .onChange(of: letter.id) { _, _ in isEditing = false; syncFields(); configureSpeech() }
        .onChange(of: letter.transcription) { _, _ in configureSpeech() }
        .onChange(of: letter.speechSubstitutions) { _, _ in configureSpeech() }   // enrichment landed
        .onChange(of: focus) { oldValue, _ in saveField(oldValue) }
        .onChange(of: letter.updatedAt) { _, _ in if focus == nil { syncFields() } }
        .sheet(isPresented: $showChat) { ChatSheet(letterID: letter.id).environmentObject(c) }
        .sheet(isPresented: $showAsk) { AskSheet().environmentObject(c) }
    }

    private func syncFields() {
        titleText = letter.title ?? ""
        fromText = c.sender?.displayName ?? ""
        toText = c.recipients.map(\.displayName).joined(separator: ", ")
        dateText = letter.dateValue ?? ""
    }

    /// Saves whichever field just lost focus (on Enter or tap-away).
    private func saveField(_ field: MetaField?) {
        switch field {
        case .title:
            var l = letter
            l.title = titleText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : titleText
            if l.title != letter.title { c.update(l) }
        case .from:
            c.updateParticipants(sender: fromText, recipients: c.recipients.map(\.displayName))
        case .to:
            c.updateParticipants(sender: c.sender?.displayName,
                                 recipients: toText.split(separator: ",").map(String.init))
        case .date:
            c.updateDate(dateText)
        case nil:
            break
        }
    }

    private func metaField(_ label: String, text: Binding<String>, field: MetaField) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(Theme.label).foregroundStyle(Theme.faint)
            TextField(label, text: text)
                .font(Theme.body).textFieldStyle(.plain)
                .focused($focus, equals: field)
                .onSubmit { focus = nil }
        }
    }

    private var pages: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: Theme.gap) {
                    ForEach(Array(c.pages.enumerated()), id: \.element.id) { idx, page in
                        if let image = loadImage(c.images.url(for: page)) {
                            VStack(spacing: 8) {
                                ZoomableImage(image: image)
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                                    .contextMenu {
                                        Button { c.beginReplace(page) } label: {
                                            Label("Replace image…", systemImage: "photo.on.rectangle")
                                        }
                                        Button(role: .destructive) { c.pendingDeletePage = page } label: {
                                            Label("Delete image", systemImage: "trash")
                                        }
                                    }
                                pageControls(page, number: idx + 1)
                            }
                        }
                    }
                    if c.pages.isEmpty {
                        Text("No page images yet — add the first below.")
                            .font(Theme.body).foregroundStyle(Theme.faint).padding(.vertical, 30)
                    }
                    addPageButton
                }
                .padding(Theme.gap)
            }
            Divider()
            imageHints
        }
        .background(Theme.surface)
    }

    /// How-to hints pinned at the bottom of the image pane, near the footer.
    private var imageHints: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("You can resize the sections to see more of the image or the transcription.")
            Text("Click the sidebar ")
                + Text(Image(systemName: "sidebar.left"))
                + Text(" to open and close the sidebar.")
        }
        .font(.system(size: 16))
        .foregroundStyle(Theme.faint)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: 460, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 14)
        .padding(.horizontal, Theme.gap)
    }

    /// Subtle per-page strip beneath each image: which page it is, plus visible Replace / Remove.
    private func pageControls(_ page: Page, number: Int) -> some View {
        HStack(spacing: 16) {
            Text("Page \(number)").foregroundStyle(Theme.faint)
            Spacer()
            Button { c.beginReplace(page) } label: {
                Label("Replace", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(TapStyle())
            .foregroundStyle(Theme.accentDeep)
            .tip("Swap in a clearer photo of this page.")
            Button { c.pendingDeletePage = page } label: {
                Label("Remove", systemImage: "trash")
            }
            .buttonStyle(TapStyle())
            .foregroundStyle(.red)
            .tip("Remove this page from the letter.")
        }
        .font(.system(size: 15, weight: .medium))
        .padding(.horizontal, 4)
    }

    /// The dashed "＋ Add page" button under the last page — appends new photos to this letter.
    /// Also accepts dropped image files for the same effect.
    private var addPageButton: some View {
        Button { c.beginAddPage() } label: {
            Label(c.pages.isEmpty ? "Add a page" : "Add page", systemImage: "plus")
                .font(Theme.label)
                .foregroundStyle(Theme.accentDeep)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
        }
        .buttonStyle(TapStyle(scale: 0.98))
        .background(RoundedRectangle(cornerRadius: 12)
            .fill(droppingPage ? Theme.accent.opacity(0.08) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(droppingPage ? Theme.accent : Theme.line,
                    style: StrokeStyle(lineWidth: 2, dash: [8])))
        .onDrop(of: [.fileURL], isTargeted: $droppingPage) { providers in
            loadDroppedURLs(providers) { urls in if !urls.isEmpty { c.addPages(from: urls) } }
            return true
        }
        .tip("Add another page to this letter.")
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.gap) {
                TextField("Title", text: $titleText, axis: .vertical)
                    .font(.system(size: 26, weight: .semibold)).textFieldStyle(.plain)
                    .focused($focus, equals: .title)
                    .onSubmit { focus = nil }

                let fieldsLayout = stacked
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 26))
                fieldsLayout {
                    metaField("From", text: $fromText, field: .from)
                    metaField("To", text: $toText, field: .to)
                    metaField("Date", text: $dateText, field: .date)
                }

                actions

                HStack(spacing: 16) {
                    Text("Transcription").font(Theme.label).foregroundStyle(Theme.faint)
                    Spacer()
                    if !letter.transcription.isEmpty {
                        Button { c.fullSizeLetter = letter } label: {
                            Label("View full size", systemImage: "arrow.up.left.and.arrow.down.right")
                                .font(Theme.small)
                        }
                        .buttonStyle(TapStyle())
                        .foregroundStyle(Theme.accentDeep)
                        .tip("Open the transcription big and centred.")
                    }
                }
                if !letter.transcription.isEmpty {
                    PlaybackBar(controller: speech)
                }
                if isEditing {
                    TextEditor(text: $draft)
                        .font(.system(size: 18))
                        .frame(minHeight: 360)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bg))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                    HStack(spacing: 12) {
                        Button { isEditing = false } label: { Text("Cancel") }
                            .buttonStyle(BigButtonStyle(filled: false))
                            .tip("Discard your edits.")
                        Button { c.saveTranscription(draft); isEditing = false } label: {
                            Label("Save", systemImage: "checkmark")
                        }
                        .buttonStyle(BigButtonStyle())
                        .tip("Keep your edits; refreshes the summary.")
                    }
                } else if letter.transcription.isEmpty {
                    Text("Not transcribed yet — press Transcribe above.")
                        .font(Theme.body).foregroundStyle(Theme.faint).italic()
                } else {
                    transcriptionView
                    Button { draft = letter.transcription; isEditing = true } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .buttonStyle(BigButtonStyle(filled: false))
                    .tip("Fix the transcription by hand.")
                }

                uncertainPanel

                if let summary = letter.summary {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Summary").font(Theme.label).foregroundStyle(Theme.faint)
                        Text(summary).font(Theme.body)
                    }.card()
                }

                if let quotes = letter.notableQuotes?
                    .split(separator: "\n").map(String.init).filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }), !quotes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Notable quotes").font(Theme.label).foregroundStyle(Theme.faint)
                        ForEach(quotes, id: \.self) { q in
                            Text("\u{201C}\(q)\u{201D}").font(Theme.body).italic()
                        }
                    }.card()
                }

                MetaPanel(letter: letter)
            }
            .padding(Theme.pad)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { paneWidth = g.size.width }
                    .onChange(of: g.size.width) { _, w in paneWidth = w }
            })
        }
        .background(Theme.bg)
    }

    /// The transcription, rendered for reading. Letters & written documents get the neat reflowed
    /// "letter view" (paragraphs are paragraphs, no early wrapping, capped reading width); computer
    /// screenshots / code keep their exact whitespace as transcribed.
    @ViewBuilder private var transcriptionView: some View {
        let layoutSignificant = TextReflow.isLayoutSignificant(
            documentType: letter.documentType, title: letter.title, transcription: letter.transcription)
        TranscriptionText(transcription: letter.transcription, documentType: letter.documentType, title: letter.title,
                          highlight: speech.spokenRange)
            .frame(maxWidth: layoutSignificant ? .infinity : 680, alignment: .leading)
    }

    /// "Questionable readings" — the words Claude flagged as uncertain, each with its reason,
    /// awaiting a verdict: Approve keeps the reading; Not right marks it "[illegible]" in the text.
    @ViewBuilder private var uncertainPanel: some View {
        let open = (LetterFile.decodeUncertain(letter.uncertainSpans) ?? [])
            .enumerated().filter { $0.element.status == "open" }
        if !open.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "questionmark.circle.fill").foregroundStyle(Theme.accentDeep)
                    Text("Questionable readings").font(Theme.label).foregroundStyle(Theme.faint)
                    Spacer()
                    Text("\(open.count) to review").font(Theme.small).foregroundStyle(Theme.faint)
                }
                Text("Claude wasn’t certain of these. Approve a reading to keep it, or mark it not right and it becomes “[illegible]”.")
                    .font(Theme.small).foregroundStyle(Theme.faint)
                ForEach(open, id: \.offset) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\u{201C}\(item.element.text)\u{201D}")
                                .font(Theme.body.weight(.semibold))
                            Text(item.element.reason).font(Theme.small).foregroundStyle(Theme.faint)
                        }
                        Spacer()
                        Button { c.resolveUncertain(index: item.offset, approve: true) } label: {
                            Label("Approve", systemImage: "checkmark.circle")
                        }
                        .buttonStyle(TapStyle())
                        .foregroundStyle(Theme.accentDeep)
                        Button { c.resolveUncertain(index: item.offset, approve: false) } label: {
                            Label("Not right", systemImage: "xmark.circle")
                        }
                        .buttonStyle(TapStyle())
                        .foregroundStyle(.red)
                    }
                    .font(.system(size: 14, weight: .medium))
                }
            }
            .card()
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            // 1 · Ask (full width) — once there's a transcription to ask about.
            if !letter.transcription.isEmpty {
                Button { showAsk = true } label: {
                    Label("Ask about the transcription", systemImage: "text.bubble")
                }
                .buttonStyle(BigButtonStyle(fullWidth: true))
                .tip("Ask Claude about this transcription; accept its fixes.")
            }

            // 2 · Transcribe / Re-transcribe (full width).
            Button { Task { await c.transcribeSelected() } } label: {
                Label(letter.transcription.isEmpty ? "Transcribe" : "Re-transcribe", systemImage: "sparkles")
            }
            .buttonStyle(BigButtonStyle(fullWidth: true))
            .tip(letter.transcription.isEmpty
                ? "Read the handwriting with Claude."
                : "Read the pages again from scratch.")

            // 3 · Copy / Export / Share — a third each (stacking only when the pane is tiny).
            let actionsLayout = actionsStacked
                ? AnyLayout(VStackLayout(spacing: 12))
                : AnyLayout(HStackLayout(spacing: 12))
            actionsLayout {
                Button { copyTranscript() } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(BigButtonStyle(filled: false, fullWidth: true))
                .disabled(letter.transcription.isEmpty)
                .tip("Copy the transcription to the clipboard.")
                Button { c.exportDOCX(letter) } label: { Label("Export", systemImage: "doc.richtext") }
                    .buttonStyle(BigButtonStyle(filled: false, fullWidth: true))
                    .tip("Save as a Word (.docx) file.")
                Button { c.shareViaGmail(letter) } label: { Label("Share", systemImage: "paperplane") }
                    .buttonStyle(BigButtonStyle(filled: false, fullWidth: true))
                    .tip("Open a Gmail draft with this letter.")
            }

            // "See modern chat view" — the correspondence-as-chat view (beta; being built out).
            // Kept beneath the transcription's actions for now.
            if c.correspondence(forLetter: letter.id).count > 1 {
                Button { showChat = true } label: {
                    Label("See modern chat view (beta)", systemImage: "bubble.left.and.bubble.right")
                }
                .buttonStyle(BigButtonStyle(filled: false, fullWidth: true))
                .tip("Preview the whole correspondence between these two people as a chat (work in progress).")
            }

            if copied {
                Label("Copied to clipboard — paste wherever!", systemImage: "checkmark.circle.fill")
                    .font(Theme.label)
                    .foregroundStyle(Theme.accentDeep)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 18)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.accent.opacity(0.16)))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.accent, lineWidth: 1.5))
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.7), value: copied)
    }

    /// Copies the full transcription to the clipboard and flashes a confirmation.
    private func copyTranscript() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(letter.transcription, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
            copied = false
        }
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.label).foregroundStyle(Theme.faint)
            Text(value).font(Theme.body)
        }
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { letter.title ?? "" },
            set: { var l = letter; l.title = $0.isEmpty ? nil : $0; c.update(l) }
        )
    }
}

struct MetaPanel: View {
    let letter: Letter
    @State private var expanded = true
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                metaRow("Possible location", letter.metaLocation)
                metaRow("Likely relationship", letter.metaRelationship)
                metaRow("State of the relationship", letter.metaRelationshipState)
                metaRow("Writer's goals", letter.metaWriterGoals)
                metaRow("Handwriting — likely sex & age", letter.metaHandwriting)
                metaRow("Suspected writer", letter.metaSuspectedWriter)
            }
            .padding(.top, 10)
        } label: {
            Text("Meta — what the letter quietly reveals").font(Theme.big).foregroundStyle(Theme.faint)
        }
        .card()
    }
    @ViewBuilder private func metaRow(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.label).foregroundStyle(Theme.faint)
            Text(value ?? "—").font(Theme.body)
        }
    }
}

// MARK: - Transcription rendering (shared by the pane and the full-size window)

/// Renders a transcription for reading: letters/written documents reflowed in a beautiful serif;
/// screenshots / code verbatim in monospace. Shared by the detail pane and the "View full size" view.
struct TranscriptionText: View {
    let transcription: String
    let documentType: String?
    var title: String? = nil
    var serifSize: CGFloat = 21
    var monoSize: CGFloat = 16
    var paragraphSpacing: CGFloat = 18
    var highlight: NSRange? = nil          // word being read aloud (letter view only)

    /// The flowed text the letter view both displays and reads aloud — keep them identical so the
    /// read-aloud highlight ranges line up with what's on screen.
    static func flowed(_ transcription: String) -> String {
        TextReflow.paragraphs(transcription).joined(separator: "\n")
    }

    var body: some View {
        if TextReflow.isLayoutSignificant(documentType: documentType, title: title, transcription: transcription) {
            Text(transcription)
                .font(.system(size: monoSize, design: .monospaced))
                .lineSpacing(6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // Letters: justified, flowing paragraphs separated by real space.
            JustifiedText(
                text: Self.flowed(transcription),
                font: NSFont(name: "Hoefler Text", size: serifSize) ?? .systemFont(ofSize: serifSize),
                color: Theme.inkNS,
                lineSpacing: serifSize * 0.43,
                paragraphSpacing: paragraphSpacing,
                highlight: highlight)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The "View full size" reading view: a dimmed scrim filling the window with the transcription
/// card centred in the middle. Big and beautifully set. Dismisses on Close or a click outside.
struct FullTranscriptionView: View {
    @EnvironmentObject var c: ArchiveController
    let letter: Letter

    private func close() { c.fullSizeLetter = nil }

    var body: some View {
        ZStack {
            Color.black.opacity(0.40).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }          // click outside the card → dismiss
            card
                .frame(maxWidth: 820, maxHeight: 880)
                .padding(28)
                .shadow(color: .black.opacity(0.35), radius: 44, y: 18)
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button { close() } label: { Label("Close", systemImage: "xmark") }
                    .buttonStyle(BigButtonStyle(filled: false, compact: true))
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let title = letter.title, !title.isEmpty {
                        Text(title).font(Theme.letterFace(32))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let date = DateDisplay.numericUK(letter.dateValue) {
                        Text(date).font(Theme.sans(15)).foregroundStyle(Theme.faint)
                    }
                    TranscriptionText(transcription: letter.transcription, documentType: letter.documentType,
                                      title: letter.title, serifSize: 24, monoSize: 17, paragraphSpacing: 20)
                        .padding(.top, 6)
                }
                .padding(.horizontal, 56).padding(.vertical, 40)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)   // centre the reading column within the card
            }
        }
        .background(RoundedRectangle(cornerRadius: 20).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.line))
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }
}

