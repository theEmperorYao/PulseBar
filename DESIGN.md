# PulseBar

A quiet, precise macOS instrument for a developer's desk. The visual reference is the approved dark graphite hover prototypes in `../output/imagegen/istat-process-cores-20261212/`.

- Compact overview: 272 × 500 pt, short readings and 60-second traces. One active section, accent only on the selection.
- Context detail: 440 × 600 pt, task tabs for CPU overview / individual cores / GPU / processes. Native pinning and edge-aware positioning.
- SF Pro for language, rounded/monospaced digits for measurements. 8 pt rhythm, 16 pt major insets, restrained 12–16 pt corners.
- Blue CPU, lilac memory, teal networking, amber for a deliberate force-termination action. Hairlines, minimal nested cards, real vibrancy.
- Hover delay 220 ms; pointer can cross into the detail window. Only the pin button or Cmd-P pins the inspector. Outside clicks dismiss both unpinned panels. No data removed simply to create whitespace.
- Truthful data: real logical core count, unsupported sensors explicitly unavailable, rates and totals clearly scoped. Core identity is only classified when the OS offers reliable mapping.
- Normal app quit, SIGTERM and SIGKILL are different actions. Fresh process identity and ownership checks are mandatory.
- Native SwiftUI/AppKit accessibility labels, scalable text, VoiceOver-friendly values, keyboard shortcuts for pin, close and quit.

- Vertical scrolling on the overview changes modules; CPU header scrolling changes tabs. Right-side data/list scrolling remains standard. Ignore momentum navigation, honor reduced motion.
- Explicit fan-control enable routes directly to the relevant System Settings approval page when needed; returning to the app refreshes authorization without extra searching.

- Menu-bar entry follows the user's iStat reference: a wider per-core blue histogram is the visual anchor, followed by restrained lilac memory and teal SSD capacity meters. Use one-line numerals, soft translucent plot material, fine corners, and no vertical labels or hard dividers.
- Pinning controls window lifetime only; overview hover always remains navigable outside modal process confirmation. Native tracking complements SwiftUI hover, and old dwell work is invalidated on row changes.

- Latest user direction: prioritize compactness. Combined status item is 90 pt (CPU-only 52 pt), with no persistent numerals or labels. Keep actual numbers in the tooltip/inspector and preserve the original reference's graph-led hierarchy.

- Superseding menu-bar direction: reproduce the provided reference layout with vertical CPU/MEM/SSD captions, blue histogram/capacity tracks and two stacked upload/download rates, total 173 pt. Prior experimental colored/icon layouts are superseded.
- Responsiveness takes priority over transition effects: switch detail content in place, never reanimate/reposition a visible panel, and publish each complete telemetry sample once.
