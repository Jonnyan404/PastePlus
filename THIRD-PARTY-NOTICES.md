# Third-Party Notices

PastePlus incorporates or links against the following third-party open-source libraries and platform SDKs. All third-party components remain subject to their respective licenses.

## macOS Dependencies (`Package.resolved`)

| Package | Version | License | Source |
| --- | --- | --- | --- |
| Sparkle | `2.9.6` | MIT (with BSD-2-Clause / zlib subcomponents) | https://github.com/sparkle-project/Sparkle |
| SQLite3 (macOS System) | System | Public Domain | https://www.sqlite.org |

## Windows Dependencies (`windows/Directory.Packages.props`)

| Package | Version | License | Notes |
| --- | --- | --- | --- |
| Microsoft.Data.Sqlite | `10.0.14` | MIT | SQLite ADO.NET provider |
| SQLitePCLRaw (transitive) | `2.1.13` | Apache-2.0 | Native SQLite bindings (compatible with GPLv3) |
| Microsoft.Windows.CsWin32 | `0.3.367` | MIT | Build-time Win32 P/Invoke source generator |
| BouncyCastle.Cryptography | `2.7.0` | MIT | Ed25519 signature verification for update feeds |
| Velopack | `1.2.161` | MIT | Windows installer & auto-update framework |
| ZXing.Net | `0.16.11` | Apache-2.0 | QR code generation and decoding (compatible with GPLv3) |
| Microsoft.Web.WebView2 (transitive) | `1.0.3719.77` | BSD-3-Clause | Platform web component |
| Microsoft.WindowsAppSDK.WinUI | `2.6.4` | Microsoft Software License Terms | Proprietary Microsoft SDK; covered by the **GPLv3 Section 7 Exception** in [`LICENSE-EXCEPTION.md`](LICENSE-EXCEPTION.md) |
| Microsoft.WindowsAppSDK.Runtime | `2.6.4` | Microsoft Software License Terms | Self-contained WinUI 3 runtime; covered by the **GPLv3 Section 7 Exception** in [`LICENSE-EXCEPTION.md`](LICENSE-EXCEPTION.md) |

### Windows Test-Only Dependencies (Not Distributed)

| Package | Version | License |
| --- | --- | --- |
| Microsoft.NET.Test.Sdk | `18.11.0` | MIT |
| xunit | `2.9.3` | Apache-2.0 |
| xunit.runner.visualstudio | `3.1.5` | Apache-2.0 |

## Platform Fonts & Icons

- **macOS:** Uses a vendored subset of 84 Lucide vector PDF icons sourced from `lucide-icons-swift` `1.48.0` (ISC, see `Resources/Lucide-LICENSE`, https://github.com/JakubMazur/lucide-icons-swift) and Apple system SF Symbols / fonts.
- **Windows:** Uses Windows system `Segoe Fluent Icons` glyphs (no third-party icon fonts bundled).
