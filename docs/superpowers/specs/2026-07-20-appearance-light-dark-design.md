# Appearance: Light / Dark Toggle

## Goal

Add a user-selectable **dark / light** appearance in Settings. Dark remains the default GrokNight palette. Light is a new neutral paper surface. **Accent and semantic colors stay identical** across both modes.

## Decisions

- Modes: **dark | light only** (no system follow)
- Approach: dual `ThemePalette` + global current theme (`PanelTheme`), read via `PanelDesign` tokens
- Persist in `AppSettings.appearance` (default `dark`; missing field decodes as dark)
- Settings → 通用: segmented picker, instant apply
- AppKit panels set `NSAppearance` (`darkAqua` / `aqua`) and settings window `nsBgBase` on change

## Tokens

| Token | Dark | Light |
|-------|------|-------|
| bgBase | `#0A0A0A` | `#F4F4F6` |
| bgElevated | `#111111` | `#FFFFFF` |
| bgHighlight | `#1E1E22` | `#EBEBEF` |
| bgHover | `#323237` | `#E0E0E6` |
| bgSidebar | `#0F0F10` | `#ECECF0` |
| textPrimary | `#E1E1E1` | `#1C1C1E` |
| textSecondary | `#C8C8C8` | `#3A3A3C` |
| textMuted | `#787878` | `#8E8E93` |
| textDim | `#6C6C6C` | `#AEAEB2` |
| border | `#414141` @0.9 | `#C7C7CC` @0.95 |
| borderSubtle | white @0.08 | black @0.08 |
| accent / accentSecondary / danger / success / warning / kind* | shared | shared |
| tray / card shadows | stronger black | softer black |

Shared accents: accent `#BB9AF7`, accentSecondary `#7AA2F7`.

## Runtime

1. Load settings → `PanelTheme.apply(appearance)`
2. User toggles → persist → `PanelTheme.apply` → `AppSettingsChange.appearanceChanged` → panels `applyAppearance`
3. SwiftUI roots use `appColorScheme()` (`.dark` / `.light`) for native controls; painted chrome uses tokens

## Out of scope

System-adaptive mode, app icon theming, high-contrast theme.
