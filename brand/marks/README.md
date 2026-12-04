# Combray marks

All the icon and name exploration for the first public release, saved 4 December 2026.

## First pick (4 December 2026)

- **App Store name:** Combray (7/30).
- **Subtitle:** In Search of Lost Time (22/30).
- **Promotional text:** Read illegible letters at last. Dip the Madeleine in the tea: use Combray to unravel the past. (94/170)
- **Keywords** (they do the search work, 100/100): `transcribe,handwriting,cursive,decipher,illegible,letters,read,genealogy,family,history,old,ocr,scan`
- **Description** (3,148/4,000): Labern's opening section (being rewritten; up to about 1,540 characters fits), then HOW IT WORKS (a technical walk-through: capture, transcription with Claude, the structured record, checking, the archive, the account), then USE CASES. Screenshots come from the next version. Ready to paste: `app-store-description.txt`.
- **Icon shortlist:** as it was (no border), B or D. The text presentation (tile + Combray™) is the strongest part of the system.
- **Words in one ink**, no gold; the gold is only the slash in the icon.

## Locked

- **Mark:** the R3 madeleine (the "half-set, upright" madeleine): sketched in ink on the left of an upright gold slash, solid on the right with the fan cut out. It is used both as the app icon and as the text mark beside the name.
- **Colour:** slightly off black on cream first (`#1A1918` on `#FAF5EB`, slash `#B0761A`). Black (`#0B0B0B`) is secondary.
- **Name:** Combray or Combray Scribe. **Subtitle:** In Search of Lost Time (the dash in "Combray Scribe — In Search of Lost Time" only marks the subtitle). Set in the sans (Graphik), no italics; "Scribe" and the subtitle in gold-brown `#7A5414` on cream, `#D9A93B` on black.
- **Platforms:** Mac and iOS, one icon. On iOS it is a full-bleed square (the system cuts the corners) with the madeleine about 20% larger than on the Mac plate.
- **The border is key.** The text mark is always the madeleine inside its rounded-square frame (a stroke in the text colour, never dropped, never filled). The app icon keeps its plate edge too: on cream, where the shadow can't separate it, a thin off-black rim holds the shape.
- **No colon version.** "In Search of Lost Time" is only ever the subtitle, never joined to the name.
- **App Store:** name "Combray Scribe"; the subtitle line is a functional one (candidates in `words.html`), with In Search of Lost Time in the lockups.
- **Keywords** (with the subtitle "Read illegible letters at last", 98/100): `transcribe,handwriting,handwritten,cursive,decipher,genealogy,family,history,old,diary,journal,ocr`. `words.html` rebuilds the list for any subtitle.
- **Domain:** paradoxica.co.uk only, never paradoxica.uk.

## Current picks (4 December 2026)

1. The R3 text mark on its own: tile + Combray™.
2. Combray Scribe™ as text at 44, 28 and 20px and in the PARADOX footer line, on black and cream.
3. Combray with the R3 cream icon (split, sketched and solid), its text mark and footer line, cream first, black second.

The solid madeleine stays in contention for the iOS icon and the small sizes. See `picks.html`.

## Files

- `combray-icon-cream.svg`, `combray-icon-cream-1024.png`: the locked app icon on the macOS grid (1024 canvas, 824 plate). Concept art, not yet the production icon set.
- `combray-glyph.svg`: the text-mark glyph, dark on cream.
- `final.html`: the final icon beside Combray, Combray Scribe, Combray: In Search of Lost Time and Combray Scribe: In Search of Lost Time.
- `icon-picks.html`: the icon shortlist: as it was (no border), B (lighter solid edge) and D (the text mark enlarged), each with the text presentation.
- `border.html`: the app icon with a firm border like the text mark: solid edges (A, B), an inner frame (C), the text mark enlarged (D).
- `final-plain.html`: the same four names in one ink (no gold), with the App Store name, subtitle, promotional text, description and keywords.
- `picks.html`: the current picks on one page.
- `words.html`: the text marks and lockup with the madeleine, the solid flat madeleine, the iOS icon (default, dark, tinted) and the functional subtitle candidates.
- `locked.html`: the locked system in every context (lockups, sizes, Dock, Command-Tab, App Store, iPhone home screen).
- `studio.html`: rounds one to three, every direction (M, T, H, P, R, L, S, Q).
- `shortlist.html`: the picks, the real-handwriting letters, the quill and nib, Combray / Combray, and names.
- `picker.html`, `selections.html`, `systems.html`, `front-runner.html`, `listing.html`: the picking and naming rounds, and the App Store page draft with its accuracy notes.

Each page is a single self-contained HTML file; open it in a browser.

## Still to do

The production icon: the madeleine redrawn as a clean vector, exported as macOS and iOS icon sets (asset catalog) to replace `installMadeleineDockIcon()` in `Theme.swift`, plus the new footer glyph in `px.js`.
