# Transition branch

This branch, `transition`, is the bridge between the legacy Combray and Combray v1.

| | Where | State |
|---|---|---|
| **Legacy** | `Labern/Combray`, tag `v0.15.3` (`6ab05c3`, the last commit on `main`) and branch `legacy/v0.15.3`, which also archives the v1 product site and an inventory | Preserved as it is. Never rewrite either. |
| **Transition** | This branch | Brand and site changes for the move to PARADOXICA, tested here. Not merged into `main`. |
| **v1** | The PARADOXICA company repository | Not created yet. Ships signed and notarised as a .dmg and on the Mac App Store; Windows next. |

## What changed here

- The site uses the Combray text logo (the madeleine in its rounded-square border, Combray™ in the sans) in the header, the hero and the footer.
- The maker's line is the company mark, ★★★★★ × PARADOX, linking to paradoxica.co.uk, with © PARADOXICA Ltd. Labern's name is gone from it.
- "Mac only, for now" is gone; the hero reads "For Mac · Windows next".
- The minimum system is macOS 14, as `Package.swift` says (the site said 13).
- **Type (owner, 4 Dec 2026): "Sans in text logo, the serif for the app itself."** The text logo is always the sans; the app's interface and reading text keep the serif.
- Download links and the Homebrew tap still point at `Labern/Combray`. They move with v1.

## Blockers for v1, found by reading the code

1. **Sign in with Claude must go.** `ClaudeAuth` signs in with Claude Code's own OAuth client ID. Since February 2026 Anthropic's terms allow subscription OAuth only in Anthropic's own apps; a third-party app that offers it breaks the terms and can be cut off. Replace it with Combray's own transcription service (no Claude account needed), and keep "your own API key" as an option.
2. **The neural voice downloads executables.** `NeuralVoice` fetches the sherpa-onnx binaries and the Kokoro model at first use and runs them with `Process`. App Store guideline 2.5.2 forbids downloading executable code, and the sandbox blocks running it. Bundle sherpa-onnx as a library; the model may still be downloaded as data.
3. **The model is a generation old.** `AnthropicClient` defaults to `claude-opus-4-8` ($5 / $25 per million tokens). `claude-opus-5-5` is newer and cheaper ($4 / $20).
