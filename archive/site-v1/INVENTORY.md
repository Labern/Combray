# Combray site: v1 inventory and release IA

Source: `docs/index.html` (byte-identical to `archive/site-v1/index.html`), README (v0.15.3), `docs/KNOWLEDGE.md`, `Sources/`.

## 1. v1 content inventory

**Nav:** Combray wordmark + madeleine · Features · Reading · Everything · Download (pill CTA).

**Hero:** eyebrow "For macOS". H1 "Every letter, kept forever." Lede: photographs letters, transcribes with Claude, searchable archive. Tagline "One bite of the madeleine brings it all back." CTAs: Download for Mac (.pkg from GitHub releases) and Install with Homebrew. Pill: "Currently requires a Claude subscription — sign up here". Meta: "macOS 13+ · ~~Free for 28 days~~ Free right now for a limited time". Hero shot: `feature-side-by-side.png` in a faux window.

**Install section:** "Start reading tonight." Price card (28-day trial struck through, free now), .pkg button, brew one-liner with Copy, "macOS 13 or later · Apple Silicon", "paid Claude plan, for now", "First launch: right-click → Open (not notarized)", "Lifetime license — coming soon".

**How it works:** capture → transcribe → read → keep.
- 01 Capture & Transcribe (`feature-side-by-side.png`): QR/iPhone, drag-drop, choose files; faithful cursive; auto title/sender/recipients/date/summary; side-by-side; "Sign in with your Claude plan — no API key".
- 02 Read & Read Aloud (`feature-read-aloud.png`): justified serif; word highlight; ±15s; position/total timer; "natural British voice, built in", gender-matched.
- 03 Full-size Reading (`feature-full-size.png`): centred column; "UK dates (DD/MM/YYYY) throughout"; Light/Dark.
- 04 Organise & Search (`screenshot.png`): People, Years, ranked full-text search, pin up to 3.

**"Every mode" grid (9 cards):** iPhone capture · Chat view (beta) · Export to Word · Share to Gmail · Meta insights · Endearment → real name · Automatic updates · iCloud backup · Light & Dark.

**Dark band, "Your letters are yours":** plain Finder folders, `~/…/Combray/Letters/7/` listing (page JPG, `letter.json`, `transcription.txt`).

**Closing CTA:** "Bring the letters back." Download / Install options.

**Footer:** madeleine line, "Made by Labern" → GitHub, "Mac only, for now", © 2026. Back-to-top button, scroll reveal, no PARADOX branding.

Screenshots: 4 PNGs. All show the current madeleine icon/UI, so they will need re-shooting once the logo is settled.

## 2. Inaccurate or stale on v1

| # | Claim | Reality |
|---|---|---|
| 1 | "macOS 13+" (twice) | `Package.swift` requires **macOS 14**. |
| 2 | "Sign in with your Claude plan — no API key" / "requires a Claude subscription" | The OAuth flow reuses **Claude Code's client_id** and sends Claude Code's identity line as the first system block to avoid a 429 (`AnthropicClient.swift`, KNOWLEDGE "GOTCHA"). Anthropic's terms reserve subscription OAuth for its own clients, so the public release shouldn't market this. It's also an App Review risk. The release site should present an **Anthropic API key** (already supported: `x-api-key`, Settings, `ANTHROPIC_API_KEY`). |
| 3 | Trial / "free for a limited time" / "Lifetime license — coming soon" | Combray is now free. Drop all pricing copy. |
| 4 | "First launch: right-click → Open (not notarized)" | Obsolete once the .dmg is notarised. (macOS 15 also removed the right-click bypass.) |
| 5 | "A natural British voice, **built in**" | Not built in. The Kokoro model and sherpa-onnx engine **download on first use** from github.com/k2-fsa into App Support. |
| 6 | Data at `~/Documents/Combray/letters/` (README) | Since v0.7 it's `~/Library/Application Support/Combray/Letters/<n>/`. The site shows `~/…/` and dodges this, but the README is wrong. |
| 7 | "UK dates (DD/MM/YYYY) throughout" | The reading view uses DD/MM/YYYY. The sidebar uses "1st November, 1963". |
| 8 | "Share to Gmail — one click" | Opens Gmail compose in **Google Chrome** specifically. Without Chrome the claim fails. |
| 9 | Homebrew cask → .pkg | The cask must be repointed (and the sha256 bumped) if the release ships a .dmg. |
| 10 | "Made by Labern" → GitHub | Release brand is ★★★★★ × PARADOX. |
| 11 | "yes, the icon is a madeleine" | Only true if R3 wins. If "The letter" wins, it's false. |

## 3. What the app does that v1 doesn't mention

- **Ask**: chat with Claude about a letter, with the page images attached (v0.15.0).
- **Questionable readings review**: Claude flags uncertain spans, and you approve or replace each one.
- **Document-type-aware titles**, not just "Letter to X from Y".
- **Notable quotes** card and **summary** card.
- **Canonical People resolution**: "Mother"/"Mummy" → "Mum (Vivienne)". Decisions persist in `people.json`.
- **Model choice** in Settings: Auto/Best = Opus 4.8, Fast = Sonnet 4.6, with automatic fallback to Sonnet.
- **Retries with backoff** on Anthropic overloads.
- **Restore the original AI transcription** after edits (`aiTranscription`).
- **Replace or delete a page image**, add pages, pinch-zoom and pan.
- **Copy** the transcription to the clipboard.
- **LAN web viewer** (`WebServer`, :8788): read the archive from another device on the same Wi-Fi.
- Read-aloud speaks **dates, times and old money** in English (£sd).
- **Proust quote bar** footer.
- Archive **self-rebuilds** from `letter.json` if the index is lost.

## 4. How it talks to Claude, and other network calls (for the privacy page)

- Mac → `api.anthropic.com/v1/messages` directly. No Combray server. Page JPEGs go base64 in the request with a JSON-schema output.
- Credential: currently `credentials.json` (0600) in App Support, not the Keychain. That's fine for dev, but **for release, store the API key in the Keychain**: signed builds don't hit the ACL problem that forced the file.
- Other egress: `api.github.com` (updater, .dmg build only) · `github.com/k2-fsa` (voice download) · Chrome/Gmail (share, user-initiated).
- Local listeners: :8787 (iPhone capture) and :8788 (web viewer), both **unauthenticated, plain HTTP on the LAN**. Worth a professional-standard look before release: at minimum a per-session token in the QR URL.

## 5. Release blockers for the other workstream (App Store)

- Self-updater must be compiled out of the MAS build.
- Downloading and executing the sherpa-onnx binary violates Guideline 2.5.2. Bundle the engine or drop neural voice in MAS.
- Sandbox needs `network.server` for the capture/viewer servers. Share via Chrome needs a fallback.
- App Store Connect requires a **Privacy Policy URL** and a **Support URL**. The site must host both.

## 6. Proposed information architecture

```
/combray/                     (px.js PARADOX header)
  Hero
    [MARK SLOT: "The letter" | R3. One component, both sizes]
    Combray · one-line promise
    Primary: Mac App Store badge
    Secondary: Download .dmg (signed & notarised · vX.Y.Z · size · SHA-256)
    Small: Homebrew one-liner
    Requirements: macOS 14+ · Apple Silicon · your own Anthropic API key
    Hero screenshot (side-by-side)
  How it works: Capture → Transcribe → Read → Keep (4 beats, one visual each)
  Features: grouped cards
    Capture: iPhone QR, drag-drop, add/replace pages
    Transcribe: faithful hand, structured details, questionable readings, model choice
    Read: justified view, full size, read aloud
    Understand: Ask, meta, notable quotes, people resolution, chat view
    Keep: Word export, Copy, Gmail, iCloud backup, LAN viewer
  Privacy & your API key (dark band)
    What leaves your Mac (page images → Anthropic only) · no Combray server · no analytics
    Where the key lives (Keychain) · how to get one (console.anthropic.com) · rough cost per letter
    Anthropic API data policy link
    Your files: real path, folder listing
  Install: App Store vs .dmg vs Homebrew (table: updates, sandbox, voice)
  FAQ: cost · accuracy/languages · same-Wi-Fi for iPhone · offline? · uninstall/data
  Closing CTA (badge + .dmg)
  (px.js PARADOX footer) + links: Privacy · Support · Release notes · GitHub

/combray/privacy/            required by App Store Connect
/combray/support/            required by App Store Connect (contact, FAQ link, version check)
/combray/releases/           changelog (optional; can link GitHub releases)
```

Technical: self-hosted fonts, no third-party JS beyond `/px.js`, a strict CSP, OG/Twitter card, `SoftwareApplication` JSON-LD, versioned download URL with a published checksum.
