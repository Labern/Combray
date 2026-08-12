// The studio card — ★★★★★ × PARADOX — shown for a beat when Combray opens.
//
// The card itself is not written here. It is Resources/studio-card.html, a copy of the
// one master at ~/Desktop/★★★★★/brand/studio-card.html (refresh with scripts/sync-brand.sh),
// and it is the same file every app of ours loads: a mark that exists twice starts
// drifting the moment one copy is edited. This file only puts a window under it and
// takes the window away again.
//
// Combray shows the WORDMARK variant — the studio's mark, a thin grey rule, then COMBRAY
// set in Didot, the face its own wordmark already uses. Monochrome, and it needs nothing
// from the app to exist. (The other variant leads with the app's own logo and drops the
// rule; both are spec'd in ★★★★★/STYLE.md §5b.)
//
// Two rules it must never break:
//   · it never becomes key, so it cannot swallow a keystroke meant for a letter;
//   · it never survives its welcome — timer, click or keypress, whichever comes first.
import AppKit
import WebKit

@MainActor
final class StudioCard: NSObject {

    private var panel: NSPanel?
    private var web: WKWebView?
    private var timer: Timer?
    private var monitors: [Any] = []
    private var dismissed = false

    /// for --render-card, which has to photograph the card's own view
    var panelWindow: NSPanel? { panel }

    private let lifetime: TimeInterval = 1.94
    private let fade: TimeInterval = 0.32

    static var cardHTML: String? {
        guard let url = Bundle.module.url(forResource: "studio-card", withExtension: "html") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Nothing to show if the card was not bundled — a missing brand asset is never a
    /// reason for an app not to open.
    func show() {
        guard let html = StudioCard.cardHTML else { return }

        let size = NSSize(width: 460, height: 300)
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = NSRect(x: (screen?.frame.midX ?? 400) - size.width / 2,
                           y: (screen?.frame.midY ?? 300) - size.height / 2,
                           width: size.width, height: size.height)

        // .nonactivatingPanel is why this is a panel and not a window: it can be on screen
        // without the app taking over from whatever was in front of it.
        let p = NSPanel(contentRect: frame,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear          // so the card's rounded corners are corners
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let info = Bundle.main.infoDictionary ?? [:]
        let product = (info["CFBundleName"] as? String) ?? "Combray"
        let year = Calendar.current.component(.year, from: Date())

        let cfg = WKWebViewConfiguration()
        // The parameters go in ahead of the card as a script at document start: the card
        // is handed over as a STRING (it is self-contained, so it needs no origin) and a
        // string has no URL to hang a query on.
        let params: [String: String] = [
            "variant": "wordmark",
            "product": product,
            "face": "didot",          // Combray's own wordmark is Didot; the card answers in it
            "year": String(year),
            "mode": "panel",
            "ms": String(Int(lifetime * 1000)),
        ]
        if let json = try? JSONSerialization.data(withJSONObject: params),
           let js = String(data: json, encoding: .utf8) {
            cfg.userContentController.addUserScript(
                WKUserScript(source: "window.PARADOX_PARAMS = \(js);",
                             injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }

        let v = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: cfg)
        v.setValue(false, forKey: "drawsBackground")
        v.autoresizingMask = [.width, .height]
        v.loadHTMLString(html, baseURL: nil)

        p.contentView = v
        p.alphaValue = 0
        p.orderFrontRegardless()            // never makeKey — see the rules at the top
        p.animator().alphaValue = 1

        panel = p
        web = v

        timer = Timer.scheduledTimer(withTimeInterval: lifetime, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.dismiss() }
        }
        // A click anywhere, or any key struck while it is up, sends it away. The monitors
        // are local — they watch this app's own events and pass them on, so a keystroke
        // still reaches whatever is underneath.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] ev in
            guard let self = self else { return ev }
            if ev.window === self.panel { self.dismiss(); return nil }
            self.dismiss(); return ev
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] ev in
            self?.dismiss(); return ev
        } as Any)
    }

    func dismiss() {
        guard !dismissed, let p = panel else { return }
        dismissed = true
        timer?.invalidate(); timer = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = fade
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            p.orderOut(nil)
            p.contentView = nil
            Task { @MainActor in self?.web = nil; self?.panel = nil }
        })
    }
}

/// `Combray --render-card <png>` — puts the card up and photographs it, the same way the
/// other `--render-*` flags photograph the UI. A card is the one thing that cannot be
/// verified by assertion; you have to look at it.
@MainActor
func renderStudioCardPNG(to path: String) {
    let card = StudioCard()
    card.show()
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
        guard let v = card.panelWindow?.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(1) }
        v.cacheDisplay(in: v.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            print("wrote \(path) — \(Int(v.bounds.width))×\(Int(v.bounds.height))")
        }
        exit(0)
    }
}
