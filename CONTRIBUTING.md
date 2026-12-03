# Contributing to PastePlus

Thank you for your interest in contributing to **PastePlus**! PastePlus is a dual-platform native desktop suite written in **Swift 6** (macOS 14+) and **C# / .NET 10 / WinUI 3 Native AOT** (Windows 10/11).

## 1. Before You Open a Pull Request

- For bugs, use the [Bug Report](https://github.com/k7airos/PastePlus/issues/new?template=bug_report.yml) template and specify your platform (`macOS` or `Windows`), app version, and OS version.
- For large features or UI changes, open a Feature Request issue first to align on scope and cross-platform parity.
- Keep PRs focused: one bug fix or cohesive feature per PR, without unrelated formatting churn.

## 2. Local Development & Testing

### macOS (`Sources/`)

Requirements: macOS 14+ (Apple Silicon), Xcode 16+ / Swift 6 toolchain.

```bash
# Run core behavior tests
swift run PastePlusCoreBehaviorTests

# Compile debug executable
swift build --product PastePlus

# Build an unsigned local .app bundle for testing (no Developer ID required)
Scripts/build-app.sh --adhoc
```

> **Note:** Ad-hoc builds disable official Sparkle update feeds automatically. Official signed & notarized releases are built by the maintainer.

### Windows (`windows/`)

Requirements: Windows 10 (19041+) or Windows 11, [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0), and Visual Studio Build Tools / C++ Desktop workload (only needed for Native AOT publishing).

```powershell
cd windows
dotnet test tests\PastePlus.Tests
dotnet run --project src\PastePlus.App
```

On macOS, you can still run all Windows unit tests and compile-check the entire Windows solution:

```bash
bash windows/scripts/check-on-mac.sh
```

## 3. Coding Conventions

- **macOS (Swift):** 4-space indentation, `@MainActor` for UI mutations, reusable business logic in `Sources/PastePlusCore/`, regression checks in `Sources/PastePlusCoreBehaviorTests/main.swift`.
- **Windows (C#):** Code-only WinUI 3 (no XAML), 100% Native AOT friendly (no reflection), shared SQLite schema parity with macOS, xUnit tests in `windows/tests/PastePlus.Tests/`.
- **Bilingual UI:** All user-facing strings must be localized in both Simplified Chinese (`zh-Hans`) and English (`en`) via `L(zh, en)`.
- **Commit Messages:** Follow [Conventional Commits](https://www.conventionalcommits.org/) (e.g., `feat(macos): ...`, `fix(windows): ...`, `docs: ...`).

## 4. Contributor License Agreement (CLA)

PastePlus is **dual-licensed** under the **GNU General Public License v3.0** ([`LICENSE`](LICENSE), with the Windows App SDK Section 7 Exception in [`LICENSE-EXCEPTION.md`](LICENSE-EXCEPTION.md)) and a **commercial license** offered by the maintainer (**Kairos**). Because a standard DCO alone does not grant relicensing rights for commercial licensing, accepting external contributions requires a Contributor License Agreement (CLA).

By submitting a Pull Request to this repository and checking the CLA confirmation box in the PR template, you confirm that:

1. You have the legal authority to submit the contribution (and, if submitted on behalf of an employer, you have permission to do so).
2. You grant **Kairos** (the PastePlus maintainer) a perpetual, worldwide, non-exclusive, no-charge, royalty-free, irrevocable copyright and patent license to reproduce, prepare derivative works of, publicly display, publicly perform, sublicense, and distribute your contribution under **both** the GNU General Public License v3.0 (or later) and any commercial/proprietary license terms offered for PastePlus.
3. You retain ownership of the copyright in your own contribution.

If you are unable to agree to this CLA, please do not submit a Pull Request (you are still welcome to fork the repository under GPLv3).
