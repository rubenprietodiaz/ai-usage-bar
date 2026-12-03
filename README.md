# ai-usage-bar

Tiny macOS menu bar app that shows how much of your **Claude Code** and **Codex** subscription limits you have left.

One menu bar icon, with Claude and Codex shown side by side. Each has its app's actual mark (Claude spark / Codex cloud-terminal symbol) and two bars. When a provider is blocked and has a known reset, its bars are replaced by a live countdown; providers that still have usage keep their bars. If the reset is unknown, the bars stay in place instead of showing a made-up timer. In **Settings → Blocked countdown units**, choose Automatic, Minutes, Hours, or Days. The timer updates locally every 30 seconds and only appears when the API supplies a reliable reset time. The transparent marks are embedded into the binary, and macOS adapts them to light/dark menu bars. Set `showLogos` to `false` for just the bars/countdown, with no text labels:

* **top bar**: the 5-hour window
* **bottom bar**: the weekly window

A full bar means 100 % left; it shrinks as you spend it. The icon is a template image, so macOS draws it black or white to match the menu bar. Click it for exact numbers, refresh, and settings. When recent readings predict a limit will run out before its reset, the menu-bar label shows **⚠** and that provider is marked **⚠ Stress**; the menu shows the estimated time to limit and reset. Otherwise it shows **Pace OK** with both times. Forecasts appear after at least 10 minutes of local readings. In a provider menu, if both its 5-hour and weekly windows are exhausted, the reset is the later one, since both must clear.

## Requirements

* macOS 13 or later (the GitHub DMG is universal for Apple Silicon and Intel)
* For usage readings, sign in to Claude Code (`claude`, then `/login`) and/or Codex CLI (`codex login`) first. The source build additionally needs Xcode Command Line Tools (`xcode-select --install`).

## Install

### Download

Download the latest `ai-usage-bar-<version>.dmg` from [GitHub Releases](https://github.com/rubenprietodiaz/ai-usage-bar/releases), open it and drag **AI Usage Bar.app** to **Applications**. The bundle contains the supplied Light artwork as its app icon and the matching Dark artwork as a separate resource. Sign in to the official Claude Code and/or Codex CLI first, then launch the app from Applications. For Claude, choose **Always Allow** if macOS asks whether `security` may read the `Claude Code-credentials` Keychain item. To start the app at login, add it under **System Settings → General → Login Items**.

This build is not signed or notarized. If macOS blocks the first launch, Control-click the app in Applications, choose **Open**, then choose **Open** again. You only need to do this once.

### Build from source

```sh
git clone https://github.com/rubenprietodiaz/ai-usage-bar && cd ai-usage-bar
make install      # builds and copies the single ai-usage-bar binary to ~/.local/bin
ai-usage-bar &    # or: make login   (also starts it at every login; make logout undoes it)
```

The first time, macOS asks whether `security` may read the `Claude Code-credentials` Keychain item. Choose **Always Allow**, otherwise the Claude bars stay empty.

## Configure

Click the menu bar icon → **Settings** to choose which providers appear, show or hide their logos, switch between remaining and used, and choose a refresh interval (1–15 min). Settings are saved by macOS; no JSON file or manual reload is needed. At least one provider must remain enabled.

Choose **Check for Updates…** in the menu to query GitHub Releases. If a newer version exists, the app downloads its DMG to Downloads and checks its size and SHA-256 digest against GitHub's release metadata before opening Finder. Quit the app, open the DMG and drag the new copy into Applications, replacing the old one. This copy is deliberately manual: the app is unsigned and unnotarized, so replacing or launching a downloaded app programmatically could bypass or confuse macOS Gatekeeper. If macOS blocks the new copy, Control-click it in Applications and choose **Open**.

## Command line

The same binary prints the numbers and exits, so you can use it from SwiftBar, tmux, a shell prompt…:

```sh
ai-usage-bar --print           # CL 100·2  CX 0·84   (% left: 5 h · week)
ai-usage-bar --print claude    # CL 100·2
```

## Caveats

* **Undocumented endpoints.** Claude: `api.anthropic.com/api/oauth/usage`. Codex: `chatgpt.com/backend-api/wham/usage`. They work today and can change or break without notice.
* **Your tokens stay local.** The app reads the existing CLI credentials (Keychain for Claude, `~/.codex/auth.json` for Codex) and only sends them to Anthropic / OpenAI respectively. It never refreshes them: if a token has expired, the bars show as empty until you use `claude` or `codex` once. This avoids rotating a refresh token behind the CLI's back.
* **User-Agent.** Anthropic's usage endpoint returns HTTP 429 to unknown User-Agents, so the app sends `claude-code/2.1.322` (it only reads your own account's usage with your own token). If that stops working, bump the version string in `claudeUsage()`.
* **Rate limits.** Anthropic's usage endpoint answers HTTP 429 if polled too often. On any failed refresh the app keeps the last good reading (tooltip says so) and tries again at the next interval; don't set `refreshSeconds` too low.
* **Updates require an app bundle in Applications.** The menu checker works for the DMG-installed `.app`, not the source-build binary launched directly from a terminal.
* **Any failure looks the same** (`?` / empty bars). Run `ai-usage-bar --print` in a terminal to see the error on stderr.
* The numbers are account-wide, so they include usage outside the CLIs. Pace forecasts are projections from recent account-wide quota readings, not per-prompt costs or guarantees.
* Pace samples (provider, time, used percentage, reset time) are stored locally in macOS preferences for up to seven days; no conversation content is collected. Open **Usage Graph…** for the measured line, dashed depletion projection, predicted limit time and reset marker.
* Not affiliated with Anthropic or OpenAI.

## Development

```sh
make test     # logic checks + renders the icon to /tmp/rings.png
```

The build embeds both transparent PNG provider marks into the executable. The app bundle also contains the supplied Light app icon and its Dark artwork (`AppIcon-Dark.icns`); the Light one is the default bundle icon. The third-party provider marks are product trademarks and are not covered by the MIT license.

## License

MIT
