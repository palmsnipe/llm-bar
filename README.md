# LLM Bar

A macOS status bar app that shows how much usage you have left with your LLM providers.

The status bar shows the remaining percentage at a glance. Click it for the full picture: every configured account with a progress bar, percentage remaining, spend against budget, and the time until the quota resets.

Built with SwiftUI (`MenuBarExtra` + a native `Settings` scene), targeting the latest macOS (27+), and using Xcode's new JSON project format (`project.xcproj` — no `project.pbxproj`).

## Providers

| Provider | What it reads | Credentials |
| --- | --- | --- |
| OpenAI | Month-to-date spend via the [Admin Costs API](https://platform.openai.com/docs/api-reference/usage) | Admin key (`sk-admin-…`) from platform.openai.com → Org Settings → API Keys (Admin) |
| Anthropic | Month-to-date spend via the [Cost Report API](https://platform.claude.com/docs/en/manage-claude/usage-cost-api) | Admin key (`sk-ant-admin…`) from the Claude Console → Settings |
| Mistral | Month-to-date spend + organization spend limit via the [Admin API](https://docs.mistral.ai/admin/admin-api/overview) | Admin API key from backoffice.mistral.ai |
| OpenRouter | Per-key spending cap and remaining credits via [`/api/v1/key`](https://openrouter.ai/docs/api_reference/limits) | API key (`sk-or-v1-…`) from openrouter.ai → Keys |
| ChatGPT | Your plan's Codex usage windows (5-hour and weekly) via `chatgpt.com/backend-api/wham/usage` | None — reuses the local Codex CLI login |

How "remaining" is computed:

- **OpenAI / Anthropic** do not expose your budget through the API, so spend is measured against a monthly budget you set in Settings. Resets at the start of the next calendar month.
- **Mistral** reports the organization spend limit; your Settings budget is used as a fallback if none is configured (the Admin API is currently an enterprise-tier preview, so the app parses its responses defensively).
- **OpenRouter** uses the key's spending cap when one is set (with its reset schedule), otherwise the prepaid credit balance.
- **ChatGPT** subscriptions (Plus/Pro) have no official usage API. Like [CodexBar](https://github.com/steipete/CodexBar), the app reads the OAuth token stored by the Codex CLI (`~/.codex/auth.json`) and shows the tighter of the two quota windows. One-time setup:

  ```sh
  npm install -g @openai/codex
  codex login
  ```

## Status bar

The number shown in the menu bar is configurable: the lowest remaining percentage across enabled accounts (default) or the average.

## Requirements

- macOS 27 or later
- Xcode 27 or later (the project uses the JSON `project.xcproj` format introduced in Xcode 27.2 and readable by Xcode 27)

## Build & run

```sh
xcodebuild build -project LLMBar.xcodeproj -scheme LLMBar \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=NO
open build/Build/Products/Debug/LLMBar.app
```

Or open `LLMBar.xcodeproj` in Xcode and press Cmd+R.

The app runs as a menu bar agent (`LSUIElement`) — no Dock icon. Launch at login can be enabled in Settings (via `SMAppService`).

## Tests

```sh
xcodebuild test -project LLMBar.xcodeproj -scheme LLMBar \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" CODE_SIGNING_ALLOWED=NO
```

The suite covers every provider client against canned JSON responses (via a
route-based `URLProtocol` mock) and the status bar computation with fake
snapshots. No network calls or real credentials are involved.

## Privacy

API keys are stored in the macOS Keychain and sent only to the provider's own usage endpoints. Usage numbers are fetched directly from the providers; nothing else leaves your Mac.

## Project layout

```
├── LLMBar.xcodeproj
│   └── project.xcproj        # Xcode JSON project format (no pbxproj)
├── LLMBar
│   ├── LLMBarApp.swift       # MenuBarExtra + Settings scenes
│   ├── AppModel.swift        # Accounts, refresh loop, status bar text
│   ├── AppSettings.swift     # Opens the Settings window from the menu
│   ├── Models.swift          # Account, UsageSnapshot, provider kinds
│   ├── Providers.swift       # OpenAI / Anthropic / Mistral / OpenRouter / ChatGPT clients
│   ├── KeychainStore.swift   # API key storage
│   ├── MenuContentView.swift # Dropdown: progress bars, %, reset countdown
│   └── SettingsView.swift    # Accounts & preferences editor
└── LLMBarTests
    ├── MockURLProtocol.swift     # Route-based URL stubbing
    ├── ProviderClientTests.swift # Provider parsing with canned JSON
    ├── ChatGPTUsageTests.swift   # Codex window selection & auth file
    └── AppModelTests.swift       # Status bar text, persistence
```

Adding a provider is one enum case in `Models.swift` (`ProviderKind`) plus a fetch function in `Providers.swift`.

## Limitations

- Claude Pro subscription quotas are not exposed by any official API; use the Anthropic API provider (admin key) for platform spend.
- The ChatGPT provider depends on the Codex CLI login and an undocumented `wham/usage` endpoint; it can break if OpenAI changes it.
- Anthropic's `cost_report` sums to the current day; the last partial day may lag slightly behind the dashboard.
- Mistral's Admin API is in preview and restricted to enterprise plans; expect errors otherwise.
