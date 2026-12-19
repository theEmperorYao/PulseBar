# PulseBar

Native macOS app: SwiftUI + AppKit, macOS 14+, Swift Package Manager. Use Swift 5 language mode with the installed Swift toolchain. Keep third-party adaptations minimal and preserve their license/provenance; the AppleSMC bridges reference the pinned MIT Stats protocol and sensor catalog.

- Keep system sampling off the main thread, with one shared sampler.
- CPU percentages are normalized to total system capacity; individual logical cores use 0–100% each. Label this in UI.
- Never invent temperature, frequency, fan, or core topology readings. Display unsupported metrics as unavailable.
- Fan control uses an explicitly user-approved, signed helper. Never register a service, trigger administrator prompts or write physical fan settings during automated development checks. Use mock helper self-tests; real approval and adjustment belong to the user.
- Process actions require fresh identity (PID + start time) and ownership verification. Do not signal system or other-user processes. Force termination always has explicit confirmation. Never test process termination on a pre-existing process; create a disposable fixture subprocess.
- Verify changes with `swift build` and `swift test`, then build and run the .app and inspect real UI.
- Keep the app version unchanged during development. Bump it once when preparing the final commit for a batch of changes.
