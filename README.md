# LLM Bar

A macOS status bar app that shows how much usage you have left with your LLM providers.

The status bar shows the remaining percentage at a glance. Click it for the full picture: every configured account with a progress bar, percentage remaining, spend against budget, and the time until the quota resets.

Built with SwiftUI (`MenuBarExtra` + a native `Settings` scene), targeting the latest macOS (27+), and using Xcode's new JSON project format (`project.xcproj` — no `project.pbxproj`).

## Providers

| Provider | What it reads | Key needed | Where to get it |
| --- | --- | --- | --- |
| OpenAI | Month-to-date spend via the [Admin Costs API](https://platform.openai.com/docs/api-reference/usage) | Admin key (`sk-admin-…`) | platform.openai.com → Org Settings → API Keys (Admin) |
| Anthropic | Month-to-date spend via the [Cost Report API](https://platform.claude.com/docs/en/manage-claude/usage-cost-api) | Admin key (`sk-ant-admin…`) | console → Settings → Admin API Keys |
| Mistral | Month-to-date spend + organization spend limit via the [Admin API](https://docs.mistral.ai/admin/admin-api/overview) | Admin API key | backoffice.mistral.ai |
| OpenRouter | Per-key spending cap and remaining credits via [`/api/v1/key`](https://openrouter.ai/docs/api_reference/limits) | API key (`sk-or-v1-…`) | openrouter.ai → Keys |

How "remaining" is computed:

- **OpenAI / Anthropic** do not expose your budget through the API, so spend is measured against a monthly budget you set in Settings. Resets at the start of the next calendar month.
- **Mistral** reports the organization spend limit; your Settings budget is used as a fallback if none is configured (the Admin API is currently an enterprise-tier preview, so the app parses its responses defensively).
- **OpenRouter** uses the key's spending cap when one is set (with its reset schedule), otherwise the prepaid credit balance.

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

## Privacy

API keys are stored in the macOS Keychain and sent only to the provider's own usage endpoints. Usage numbers are fetched directly from the providers; nothing else leaves your Mac.

## Project layout

```
├── LLMBar.xcodeproj
│   └── project.xcproj        # Xcode JSON project format (no pbxproj)
└── LLMBar
    ├── LLMBarApp.swift       # MenuBarExtra + Settings scenes
    ├── AppModel.swift        # Accounts, refresh loop, status bar text
    ├── Models.swift          # Account, UsageSnapshot, provider kinds
    ├── Providers.swift       # OpenAI / Anthropic / Mistral / OpenRouter clients
    ├── KeychainStore.swift   # API key storage
    ├── MenuContentView.swift # Dropdown: progress bars, %, reset countdown
    └── SettingsView.swift    # Accounts & preferences editor
```

Adding a provider is one enum case in `Models.swift` (`ProviderKind`) plus a fetch function in `Providers.swift`.

## Limitations

- ChatGPT/Claude consumer subscription quotas (ChatGPT Plus, Claude Pro) are not exposed by any official API, so only API-platform usage is tracked. For similar community apps that scrape subscription usage, see [CodexBar](https://github.com/steipete/CodexBar) — a source of inspiration for this project.
- Anthropic's `cost_report` sums to the current day; the last partial day may lag slightly behind the dashboard.
- Mistral's Admin API is in preview and restricted to enterprise plans; expect errors otherwise.
