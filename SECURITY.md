# Security Policy

## Supported Versions

Security updates are provided for the latest minor release on each platform:

| Platform | Supported Version |
| --- | --- |
| macOS (Apple Silicon, macOS 14+) | `v0.20.x` |
| Windows (x64, Windows 10/11) | `v0.14.x` |

## Reporting a Vulnerability

**Please do not report security vulnerabilities through public GitHub issues.**

Instead, please report them privately using either:

1. **GitHub Private Vulnerability Reporting** (Security tab → *Report a vulnerability* on this repository), or
2. **Email:** `ancient1@agent.qq.com` with subject prefix `[PastePlus Security]`.

Please include:
- Affected platform (`macOS` or `Windows`) and version
- Reproduction steps or proof of concept
- Potential impact and any suggested remediation

We aim to acknowledge reports within **72 hours** and coordinate disclosure once a fix is ready.

## Privacy & Security Architecture

PastePlus handles sensitive clipboard and screen data, and is engineered around a strict local-first model:

- **100% Local Storage:** Clipboard history, images, todos, QR codes, and settings are stored exclusively on your device in a local SQLite database (`~/Library/Application Support/PastePlus/` on macOS; `%LOCALAPPDATA%\PastePlusData\` or user-selected folder on Windows). No account, telemetry, or cloud sync is required.
- **Password Manager Exclusion:** Concealed/transient clipboard entries (such as passwords copied from 1Password, Bitwarden, Keychain, KeePass, etc.) are ignored and never persisted.
- **No Unsolicited Network Requests:** Optional OCR translation only sends text to the user-configured HTTPS endpoint when explicitly triggered by the user.
- **Cryptographically Signed Updates:** macOS updates are verified via Sparkle EdDSA signatures (`SUPublicEDKey`); Windows updates are verified via Ed25519 signatures over `releases.win.json` before downloading or installing.
- **Release Hardening:** Internal self-debug tools (`PASTEPLUS_DEBUG_TOOLS`) are strictly excluded from release builds and verified absent during packaging.
