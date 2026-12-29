# LLM Bar

A macOS status bar app that shows how much usage you have left with your LLM providers.

![LLM Bar showing ChatGPT and Mistral usage in the menu bar](assets/screenshot.png)

Clicking a status item opens the full list: each account shows a progress bar with a **pace tick** — a notch marking where on-pace usage would sit at the current time. If the fill has passed the tick, the quota is being spent faster than the calendar. Status bar lines whose remaining percentage falls below the prorated baseline render in **orange**.

Built with SwiftUI, targeting the latest macOS (27+), and using Xcode's new JSON project format (`project.xcproj` — no `project.pbxproj`). Available in English and French (the app follows the system language).

Licensed under the [MIT License](LICENSE).

## Providers

| Provider | What it reads | Credentials |
| --- | --- | --- |
| OpenAI | Month-to-date spend via the [Admin Costs API](https://platform.openai.com/docs/api-reference/usage) | Admin key (`sk-admin-…`) from platform.openai.com → Org Settings → API Keys (Admin) |
| Anthropic | Month-to-date spend via the [Cost Report API](https://platform.claude.com/docs/en/manage-claude/usage-cost-api) | Admin key (`sk-ant-admin…`) from the Claude Console → Settings |
| Mistral (Admin API) | Month-to-date spend + organization spend limit via the [Admin API](https://docs.mistral.ai/admin/admin-api/overview) | Admin API key from backoffice.mistral.ai |
| Mistral (Vibe) | Your Vibe plan's monthly allowances via the public billing API (`/v1/billing/budget`: Vibe Code + included API budgets, with reset dates and extra windows) | The Vibe CLI key (`~/.vibe/.env`) — no extra setup; a one-time console session (Cookie header pasted in Settings) is only a fallback |
| OpenRouter | Per-key spending cap and remaining credits via [`/api/v1/key`](https://openrouter.ai/docs/api_reference/limits) | API key (`sk-or-v1-…`) from openrouter.ai → Keys |
| ChatGPT | Your plan's Codex usage windows (5-hour and weekly) via `chatgpt.com/backend-api/wham/usage` | None — reuses the local Codex CLI login |

### Automatic detection

On launch the app scans for local CLI logins and creates accounts for them: a
Codex login (`~/.codex/auth.json`) becomes a ChatGPT (Codex) account, and a
Vibe CLI key (`~/.vibe/.env`) becomes a Mistral (Vibe) account. Removing a
detected account in Settings stops it from coming back.

How "remaining" is computed:

- **OpenAI / Anthropic** do not expose your budget through the API, so spend is measured against a monthly budget you set in Settings. Resets at the start of the next calendar month.
- **Mistral (Admin API)** reports the organization spend limit; your Settings budget is used as a fallback if none is configured (the Admin API is currently an enterprise-tier preview, so the app parses its responses defensively).
- **Mistral (Vibe)** reads the plan's allowances from Mistral's public billing API (`/v1/billing/subscription` and `/v1/billing/budget` — the same endpoints the Vibe CLI itself uses) with the key stored by the Vibe CLI: the monthly Vibe Code allowance (amount, currency, reset date, plus extra windows such as the week as secondary meters) and the included API allowance. No browser session needed. If the key has no billing access, the app falls back to a one-time browser session for the [subscription page](https://admin.mistral.ai/subscription) (the plan's included allowances, embedded in its Next.js flight data like CodexBar parses it) or the console's `billing.vibeUsage` tRPC percentage: sign in at [admin.mistral.ai](https://admin.mistral.ai), then paste either a request's `Cookie` header (DevTools → Network) or all the cookie rows from DevTools → Application → Cookies into the account's "Console cookies" field in Settings — both formats work, the pasted cookie set is forwarded as-is, and the value is stored in the Keychain until the session expires. A key with Mistral Admin API access is the last resort (month-to-date spend and the organization spend limit).
- **OpenRouter** uses the key's spending cap when one is set (with its reset schedule), otherwise the prepaid credit balance.
- **ChatGPT** subscriptions (Plus/Pro) have no official usage API. Like [CodexBar](https://github.com/steipete/CodexBar), the app reads the OAuth token stored by the Codex CLI (`~/.codex/auth.json`) and shows the tighter of the two quota windows. One-time setup:

  ```sh
  npm install -g @openai/codex
  codex login
  ```

## Status bar

Two layouts, switchable in Settings:

- **Single item** — one combined percentage (lowest across accounts by default, or the average).
- **One item per account** — each enabled account gets its own status bar item with its provider's icon and percentage. Accounts with secondary metrics (Mistral's included API allowance, the non-binding ChatGPT window) stack them as a second line in the same item, with a hover tooltip naming each metric. A percentage renders in **orange** when it has fallen below the prorated share of the quota period (time left ÷ period length) — a signal that the quota won't last until the reset and it's time to slow down.

Provider icons are monochrome templates that follow the menu bar's light/dark appearance; they are the provider logos redistributed by [CodexBar](https://github.com/steipete/CodexBar) (MIT). The status items and dropdown panel are plain AppKit (`NSStatusItem` + `NSPanel`), since SwiftUI's `MenuBarExtra` cannot express a variable number of items.

## Requirements

- macOS 27 or later
- Xcode 27 or later (the project uses the JSON `project.xcproj` format introduced in Xcode 27.2 and readable by Xcode 27)

## Build & run

```sh
xcodebuild build -project LLMBar.xcodeproj -scheme LLMBar -derivedDataPath build
open build/Build/Products/Debug/LLMBar.app
```

Or open `LLMBar.xcodeproj` in Xcode and press Cmd+R.

The app is signed with the Arcinix development team (`com.arcinix.llmbar`, team `2NY568YU7U`). Development signing is stable across rebuilds, so the Keychain stops asking for the login password on every build — which happens with ad-hoc signatures, because each rebuilt binary counts as a different app to the Keychain.

The app runs as a menu bar agent (`LSUIElement`) — no Dock icon. Launch at login can be enabled in Settings (via `SMAppService`).

## Attribution

Provider logos are monochrome template SVGs: Anthropic, Mistral, and OpenRouter from [CodexBar](https://github.com/steipete/CodexBar) by Peter Steinberger (MIT), and the OpenAI mark from [simple-icons](https://simpleicons.org) (CC0). The Mistral (Vibe) and ChatGPT (Codex) provider designs follow CodexBar's research into those backends.

## Release build

```sh
xcodebuild build -project LLMBar.xcodeproj -scheme LLMBar \
  -configuration Release -derivedDataPath build
open build/Build/Products/Release/LLMBar.app
```

The Release app is optimized (~1.4 MB) and signed with the team. For a distributable archive:

```sh
xcodebuild archive -project LLMBar.xcodeproj -scheme LLMBar \
  -archivePath build/LLMBar.xcarchive
```

Versions come from `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in the project settings (bump `MARKETING_VERSION` for a new release).

## Tests

```sh
xcodebuild test -project LLMBar.xcodeproj -scheme LLMBar -derivedDataPath build
```

The suite covers every provider client against canned JSON responses (via a
route-based `URLProtocol` mock) and the status bar computation with fake
snapshots. No network calls or real credentials are involved.

## Privacy

API keys are stored in the macOS Keychain and sent only to the provider's own usage endpoints. The ChatGPT and Mistral (Vibe) accounts reuse the logins already stored on your Mac by their CLIs — the app reads them, never writes them, and never persists them. Usage numbers are fetched directly from the providers; nothing else leaves your Mac.

## Project layout

```
├── assets
│   └── screenshot.png     # Screenshot shown above
├── LLMBar.xcodeproj
│   └── project.xcproj        # Xcode JSON project format (no pbxproj)
├── LLMBar
│   ├── LLMBarApp.swift       # AppKit entry point (accessory app)
│   ├── StatusItemController.swift # NSStatusItems + dropdown panel
│   ├── AppModel.swift        # Accounts, refresh loop, status bar text
│   ├── AppSettings.swift     # The settings NSWindow (hosted SwiftUI)
│   ├── LoginDetector.swift   # Detects local Codex / Vibe CLI logins
│   ├── BrandIcons.swift      # Monochrome provider icons (template SVGs)
│   ├── Models.swift          # Account, UsageSnapshot, provider kinds
│   ├── Providers.swift       # Provider clients (OpenAI, Anthropic, Mistral, Vibe, OpenRouter, ChatGPT)
│   ├── KeychainStore.swift   # API key storage
│   ├── MenuContentView.swift # Dropdown: progress bars, %, reset countdown
│   ├── SettingsView.swift    # Accounts & preferences editor
│   └── Resources/            # Provider SVG logos (from CodexBar, MIT)
└── LLMBarTests
    ├── MockURLProtocol.swift     # Route-based URL stubbing
    ├── ProviderClientTests.swift # Provider parsing with canned JSON
    ├── ChatGPTUsageTests.swift   # Codex window selection & auth file
    ├── MistralVibeTests.swift    # Vibe percentage parsing & dotenv key
    └── AppModelTests.swift       # Status bar text, persistence, auto-detection
```

Adding a provider is one enum case in `Models.swift` (`ProviderKind`) plus a fetch function in `Providers.swift`.

## Limitations

- Claude Pro subscription quotas are not exposed by any official API; use the Anthropic API provider (admin key) for platform spend.
- The ChatGPT and Mistral (Vibe) providers depend on CLI logins and undocumented backend endpoints; they can break if OpenAI or Mistral change them.
- Anthropic's `cost_report` sums to the current day; the last partial day may lag slightly behind the dashboard.
- Mistral's Admin API is in preview and restricted to enterprise plans; expect errors otherwise.
