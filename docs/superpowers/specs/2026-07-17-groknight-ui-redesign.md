# GrokNight UI Redesign

## Goal

Restyle all PastePlus surfaces (history, todo/QR, settings) to match Grok CLI’s **GrokNight** language: near-black neutral base, magenta accent, restrained elevation. Behavior is unchanged.

## Decisions

- Always dark GrokNight (not system-adaptive)
- Full visual language via central tokens + shared components
- Keep existing layout skeletons

## Tokens

Primary palette lives in `PanelDesign`: `bgBase` `#0A0A0A`, `accent` `#BB9AF7`, text grays, semantic success/danger/warning, kind tints.

## Surfaces

- Floating trays use dark fill, subtle hairline, deep soft shadow
- Cards use elevated dark fill, left accent bar, magenta selection border
- Settings uses opaque dark window + darkAqua appearance for native controls

## Out of scope

App icon, light mode, domain/persistence changes.
