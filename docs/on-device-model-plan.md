# Combray's built-in transcriber: plan

The goal is for Combray to ship its own handwriting model that does what Opus does today: page photos in, a faithful transcription and the letter's metadata out. It runs on the Mac with no Claude in the user's path. The Claude API stays only as a backup.

## Why it has to be distilled

Claude's weights can't be exported. "Extracting" Claude's transcription skill means teaching a small open model to copy it. We generate (photo → Opus output) pairs at scale, fine-tune on them, and ship the result. The bundled model is the end product of Claude's work, and the user never touches Claude.

## Model: Qwen3-VL-2B, fine-tuned and 4-bit quantised (~1.5 GB)

- **Page-level vision-language model.** One pass reads the whole page and returns the same JSON schema `AnthropicClient` uses today: transcription, title, sender, date, uncertain spans. This is a single model, not OCR stitched to a separate metadata step.
- **Runs natively.** MLX ports exist. Apple's `MLXLanguageModel` plugs MLX models into the FoundationModels `LanguageModel` protocol (June 2026), so the app keeps one code path.
- **Licence.** Apache-2.0, so it can ship commercially.
- **Rejected: TrOCR on Vision line crops.** It's smaller (~300 MB), but it can't produce metadata and it degrades on cramped, slanted script.
- **Rejected: Apple's system model alone.** We can't fine-tune it.

## Data pipeline

1. **Gold labels:** Londaro's own archive. Each letter stores `aiTranscription` (Opus's output) and `transcription` (the hand-corrected version). The corrected text is better than Opus, so these are the highest-value pairs.
2. **Silver labels:** run Opus 4.8 over more handwriting with the existing prompt and schema, and keep its JSON. Sources need commercial-use licences. IAM and CVL are research-only, so they can serve as eval sets but not as training data.
3. **Augmentation:** rotation, blur, low light, paper texture and JPEG damage, matching what phone photos look like.
4. **Split by writer**, so the eval measures generalisation to new hands and not memorisation of one writer.

## Training

- LoRA fine-tune with `mlx-vlm` on an Apple Silicon Mac, or with a rented GPU on HF/PEFT and conversion to MLX afterwards.
- **Metrics:** character error rate (CER) against the gold set, compared with Opus and with PR 1's Vision baseline. Field accuracy for sender, recipient and date.
- **Ship gate:** CER within a few points of Opus on the held-out writers.

## Packaging and app integration (builds on PR 1)

- **Model delivery:** downloaded on first launch from a public host and stored in Application Support. Downloading model data (not code) is allowed under App Store rules, and it keeps the .dmg small.
- **`OnDeviceTranscriber`** gains a model-backed path, with PR 1's Vision path as the fallback when the model isn't downloaded yet.
- **Confidence routing:** spans the model flags as uncertain go to the Claude API only if the user has set up a key. Otherwise they go to the existing questionable-readings review.

## Decisions needed before heavy training

- **Private letters in shipped weights.** Small models memorise. Fine-tuning on the archive can let fragments of private letters surface for other users. Mitigation: train the shipped model on licensed data only, and use the archive for eval plus an optional personal adapter that never leaves this Mac.
- **Anthropic's terms.** These restrict using Claude outputs to train competing models. A narrow handwriting OCR model in your own app is a grey area, and it should be checked before a commercial release. Labels from your own hand corrections sidestep this.
- **Compute:** a local Apple Silicon Mac (free, slower) or a rented GPU (fast, roughly tens of dollars per run).
