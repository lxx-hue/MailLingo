<p align="center">
  <img src="docs/assets/app-icon.png" width="128" height="128" alt="MailLingo App Icon" />
</p>

<h1 align="center">MailLingo</h1>

<p align="center">
  Native in-place AI email translation extension for Apple Mail on macOS.
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README_zh-CN.md">简体中文</a>
</p>

---

## Features

- **In-Place Rendering & Bilingual Mode**
  - Translates incoming emails directly inside the Apple Mail message view using pure CSS + HTML DOM injection (zero JavaScript, zero popups).
  - Supports **Replace with Toggle** (one-click switch between translation and original body) and **Paragraph Bilingual** mode.
- **Three Trigger Modes**
  - **Automatic**: Translates foreign-language emails automatically when decoded by Mail.
  - **Manual**: Performs only local language detection and cache lookup (zero API tokens spent). Shows a native Mail banner button; clicking it transitions in-place to a pure CSS + SVG loading bar with a 3D multi-orbit Thinking Orb, then reloads the message in-place with the translation.
  - **Disabled**: Passes all messages through untouched.
- **Lossless MIME Engine**
  - Preserves unmodified MIME headers and subparts byte-for-byte (with proper boundary prefix checks, headerless parts, deep nesting, Quoted-Printable, Base64, GBK / ISO-8859-1 / UTF-8).
  - Strictly skips S/MIME (`pkcs7`) and PGP (`pgp-encrypted` / `pgp-signed`) messages without modification.
  - Supports HTML emails (`SwiftSoup` filtering of `code`/`pre`/`style`/`script`, raw URLs, amounts, and emails) as well as plain-text emails (`format=flowed`, `delsp`, quote levels, and `-- ` signature blocks).
- **Resilient Translation & Smart Caching**
  - OpenAI-compatible client with calibrated presets for **OpenAI**, **Google Gemini**, **DeepSeek**, **Alibaba DashScope (China Mainland / International)**, **OpenRouter**, **Ollama (Local)**, or any custom endpoint.
  - Chunked concurrent requests, HTTP `408`/`409`/`429`/`5xx` exponential backoff with `Retry-After`, partial-chunk resilience, and automatic `temperature` omission for reasoning models (`o1`/`o3`/`o4`/`gpt-5`).
  - SHA-256 v2 JSON segment-map LRU cache — prevents cross-email link collisions and lets you switch between replace and bilingual display modes without re-calling the API.
- **Polished macOS UX**
  - Pure CSS spring banner entrance with synchronized CSS Grid expansion and `prefers-reduced-motion` support.
  - Lightweight host settings app automatically quits when closing its window (`Cmd + W`), leaving no extra Dock indicator while the MailKit extension stays available on demand.

---

## Requirements

- macOS 13.0 or later
- Apple Mail
- Xcode 15.0+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) to build the `.app` + `.appex` extension

---

## Quick Start

### 1. Run Core Unit Tests

```bash
cd Packages/MailLingoCore
swift test
```

### 2. Configure Your Team & App Group

Copy the local Xcode config template (already ignored by `.gitignore`):

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Edit `Config/Local.xcconfig` and fill in your Apple Developer Team ID:

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
APP_GROUP_ID = YOUR_TEAM_ID.com.yourname.maillingo
```

> **Note:** Both `MailLingo` and `MailLingoExtension` read `MLAppGroupID` from `Info.plist` (`$(APP_GROUP_ID)`) and use `$(APP_GROUP_ID)` in their entitlements so the host app and extension share configuration and cache cleanly under App Sandbox.

### 3. Build & Install

**Option A — CLI one-step build, sign, and install:**

```bash
./scripts/build-and-install.sh
```

*(You can optionally pass `CODESIGN_IDENTITY="..."` or `APP_GROUP_ID="..."` as environment variables.)*

**Option B — Xcode IDE:**

```bash
xcodegen generate
open MailLingo.xcodeproj
```

1. Select your **Development Team** under **Signing & Capabilities** for both `MailLingo` and `MailLingoExtension`.
2. Ensure both targets have **App Sandbox**, **Outgoing Connections (Client)**, and **App Groups** enabled.
3. Build and run the `MailLingo` scheme once (`Cmd + R`), fill in your Base URL / API Key / Model, click **Test Connection**, then close the window (`Cmd + W`).

### 4. Enable in Apple Mail

1. Open **Apple Mail** → **Settings** (`Cmd + ,`) → **Extensions**.
2. Check **MailLingo**.

---

## Troubleshooting

```bash
# Check if MailKit discovered and enabled the extension (+ indicates enabled)
pluginkit -m -v -p com.apple.email.extension

# Stream live MailLingo extension logs
log stream --predicate 'subsystem == "com.yourname.maillingo"' --level debug
```

---

## Repository Structure

```text
MailLingo/
├── Config/
│   ├── Base.xcconfig                 # Default $(TeamIdentifierPrefix) App Group config
│   └── Local.xcconfig.example        # Template for local Team ID overrides (copy to Local.xcconfig)
├── MailLingo/                        # macOS SwiftUI host app (settings & Assets.xcassets AppIcon)
├── MailLingoExtension/               # Apple MailKit MEMessageSecurityHandler extension (.appex)
├── Packages/MailLingoCore/           # Core Swift Package (MIME, HTML, Cache, Pipeline, Client, Tests)
├── scripts/
│   └── build-and-install.sh          # Release build, inside-out codesign, and /Applications install
├── .github/workflows/ci.yml          # Automated `swift test` CI workflow on macos-14
└── project.yml                       # XcodeGen specification
```

---

## Privacy & Security

- Your API key and settings are stored locally inside your sandboxed App Group container (`UserDefaults(suiteName: AppGroupConfig.appGroupID)`). A Keychain migration with a shared access group is planned for future distribution builds.
- In **Manual** mode, zero network requests or API tokens are used when browsing messages; translation starts only when you explicitly click the Mail banner button.
- Signed or encrypted messages (S/MIME & PGP) are passed through untouched.

---

## Credits

- HTML parsing & DOM traversal powered by [SwiftSoup](https://github.com/scinfu/SwiftSoup).
- App icon layered vector shapes inspired by [icons.kubai.design](https://icons.kubai.design).
- Banner entrance choreography inspired by [`@Kubai087` (`999 Design Tips · 027`)](https://x.com/Kubai087/status/2127553264422129781).
- In-banner 3D multi-orbit loading orb recreated in pure CSS + SVG from [`libraries.dev/orbs`](https://libraries.dev/orbs) (`ThinkingOrb state="working"`).

---

## License

Licensed under the [MIT License](LICENSE). You are free to use, modify, and distribute this software—including for commercial purposes—provided that the original copyright notice and permission notice (attribution) in `LICENSE` are included in all copies or substantial portions of the Software.
