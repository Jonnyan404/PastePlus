# Trademark & Brand Policy

Pursuant to Section 7(e) of the GNU General Public License v3.0, the open-source license in [`LICENSE`](LICENSE) grants rights to the **source code** of PastePlus, and does **not** grant permission to use the PastePlus name, logos, icons, or official distribution identifiers in a way that implies endorsement or official origin.

## 1. Reserved Brand Assets

The following assets and identifiers are reserved by the author (**Kairos**, `https://github.com/k7airos`):

- **Product Name:** `PastePlus`
- **App Icons & Brand Artwork:**
  - `Resources/AppIconSource.svg`
  - `Resources/AppIconSource.png`
  - `Resources/MenuBarIconTemplate.svg`
  - `Resources/MenuBarIconTemplate.png`
  - `windows/src/PastePlus.App/Assets/PastePlus.ico`
- **Application Identifiers:** macOS Bundle Identifier `local.pasteplus` (and `local.pasteplus.debug`).
- **Official Update & Distribution Infrastructure:** `pasteplus.akang.store`, `akang.store/pasteplus/updates/`, and official signed/notarized binaries published by `k7airos`.

## 2. Forks and Unofficial Builds

You are welcome to fork, modify, and redistribute PastePlus under the terms of the GNU General Public License v3.0. However, if you distribute modified builds or repackaged binaries to third parties, you **must**:

1. **Choose a distinct product name** (do not call your build `PastePlus` or use a confusingly similar name).
2. **Replace the official app icons and menu bar/tray artwork** with your own assets.
3. **Change the application identifier** (macOS Bundle Identifier, Windows installer/package identity) so your build does not overwrite or collide with official PastePlus installations or user data.
4. **Remove or replace the official update feed URLs and public keys** (`SUFeedURL` / `SUPublicEDKey` on macOS, `UpdateConfig.FeedUrl` / `PublicKey` on Windows) so unofficial builds never query `akang.store` or claim to be official updates.
5. **State clearly** that your build is an unofficial fork based on PastePlus, while preserving copyright notices and GPLv3 source-availability obligations.

Personal, non-redistributed local builds compiled from unmodified source for your own machine do not require renaming.

## 3. Commercial Dual Licensing & Custom Development

If you or your organization would like to:

- License PastePlus under a **commercial / proprietary license** (without GPLv3 copyleft obligations),
- White-label or embed PastePlus capabilities into a commercial product or enterprise distribution, or
- Commission **custom native macOS (Swift/AppKit/SwiftUI) or Windows (C#/WinUI 3 Native AOT)** desktop development,

please contact: **ancient1@agent.qq.com**
