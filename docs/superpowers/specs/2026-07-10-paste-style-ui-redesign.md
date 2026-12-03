# Paste Style UI Redesign Design

## Goal

Refactor ClipboardTodoMac's visible UI to match the provided Paste-style macOS clipboard panel and replace the transparent settings window with a macOS Settings-style surface.

## Scope

- Keep clipboard monitoring, persistence, hotkeys, paste behavior, todo creation, and QR code behavior unchanged.
- Restyle the history panel as a gray rounded floating tray with a centered toolbar and horizontal white clipboard cards.
- Restyle clipboard cards with a blue header band, type label, relative timestamp, preview body, footer metadata, and a strong blue selected border.
- Keep the existing right-side history composer, but make it read as a compact inspector instead of an unrelated translucent pane.
- Replace the settings `Form` with a non-transparent Settings-style layout: left sidebar navigation and grouped white rows on a light gray background.

## Main Panel Design

The history drawer remains a bottom drawer. Its visual language changes to the Paste reference: neutral gray panel background, large outer radius, compact icon-led toolbar, horizontal card rail, white cards, blue selected state, and restrained shadows.

The toolbar keeps existing capabilities: search, content type switching, and access to conversion modes. The segmented picker remains available but should be presented as part of the toolbar rather than a heavy form control dominating the header.

Cards keep the existing data source and selection behavior. Each card shows the record kind, age, preview, content length, and card index. The preview remains selectable with mouse and keyboard, and Enter still pastes the selected record.

## Settings Design

The settings window should no longer inherit a clear panel background. It should use a normal light surface with grouped settings rows.

The settings view has three local sections:

- General: pause monitoring, auto-hide, retention days, max image size.
- Shortcuts: history hotkey, todo hotkey, apply, restore defaults.
- Permissions: current permission message or an accessibility permission note.

The sidebar is local SwiftUI state only. It does not add new settings or persistence.

## Verification

- Run `swift run PastePlusCoreBehaviorTests`.
- Run `swift build`.

## Notes

This directory is not a git repository, so the design cannot be committed from this workspace.
