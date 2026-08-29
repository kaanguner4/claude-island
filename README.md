# Claude Island

An unofficial, community-built companion overlay for [Claude Code](https://claude.com/product/claude-code) hooks on macOS. It turns Claude Code's terminal-bell-or-nothing notification system into a small, notch-shaped overlay that shows what's happening, tells you which session/project/file it belongs to, and lets you answer permission and question prompts without switching windows.

> **Not affiliated with Anthropic.** "Claude" and "Claude Code" are trademarks of Anthropic, PBC. This is an independent, third-party tool built on top of Claude Code's public [hooks](https://docs.claude.com/en/docs/claude-code/hooks) system — it is not made, reviewed, or endorsed by Anthropic. Use at your own discretion.

macOS only, for now (see [Platform support](#platform-support)).

## What it does

- Shows a compact, always-on-top card when Claude Code needs a permission decision, asks a question, finishes a task, hits an error, or has background work running.
- Labels every card with the project, file, and session it came from (`📁 project · 📄 file · #session`), so you can tell sessions apart when several are running at once.
- Suppresses duplicate notifications when you're already looking at that *exact* session's chat in VS Code — but still notifies you about a different session, even one running in the same VS Code window.
- Lets you Allow/Deny permission requests and answer AskUserQuestion prompts directly from the card.

## Requirements

- macOS 13+
- [Claude Code](https://claude.com/product/claude-code) with the VS Code extension
- Xcode Command Line Tools (for `swift build` — run `xcode-select --install` if you don't have it)

## Why there's no signed `.app` to download

Claude Island is distributed as source, and `install.sh` compiles it **on your own machine**. macOS only blocks apps that were *downloaded* pre-built and unsigned (Gatekeeper checks the "quarantine" flag that browsers/Mail attach to downloads); a binary that `swift build` produces locally never gets that flag, so there's nothing to bypass and nothing to sign. This also means installing doesn't depend on us paying for or maintaining a Developer ID certificate.

## Install

```bash
git clone https://github.com/kaanguner4/claude-island.git
cd claude-island
./install.sh
```

This builds the binary and installs:

```text
~/.local/bin/claude-island
~/.claude-island/notify.sh
~/.claude-island/permission.sh
~/.claude-island/question.sh
~/.claude-island/stop.sh
~/.claude-island/failure.sh
~/.claude-island/subagent.sh
~/.claude-island/dismiss.sh
```

It does **not** modify `~/.claude/settings.json` — that's the next step.

## Register the hooks

Merge the contents of [`claude-settings-snippet.json`](./claude-settings-snippet.json) into your `~/.claude/settings.json`, under the `"hooks"` key. If you don't already have hooks configured, you can copy the file directly:

```bash
cp ~/.claude/settings.json ~/.claude/settings.json.bak 2>/dev/null || true
# then merge claude-settings-snippet.json's "hooks" block in by hand, or with jq:
jq -s '.[0] * .[1]' ~/.claude/settings.json claude-settings-snippet.json > /tmp/merged.json \
  && mv /tmp/merged.json ~/.claude/settings.json
```

If you already have other hooks defined, do a manual merge instead of the `jq` one-liner above — it will overwrite existing entries for any hook event Claude Island also uses.

Restart Claude Code / reload the VS Code window afterward so the new hooks take effect.

## Updating

Claude Island checks GitHub for a newer release in the background (throttled to roughly once every 12 hours, piggybacking on whatever hook happens to fire — there's no persistent daemon). If a newer version is found, a small "vX.Y.Z mevcut" pill appears on non-permission cards.

To check by hand:

```bash
~/.local/bin/claude-island --check-update
```

To actually update:

```bash
cd claude-island   # wherever you cloned it
git pull
./install.sh
```

Updating is always a local rebuild, for the same Gatekeeper-avoidance reason described above — Claude Island never downloads and swaps in a pre-built binary for you.

## Platform support

This repo is macOS-only today — the app is written in Swift/AppKit (`import AppKit`, `NSWorkspace`, the Accessibility API), none of which exist outside macOS, so it simply won't build anywhere else. A Windows companion may follow as a separate project; if/when it does, it'll live in its own repo rather than this one.

## Privacy

- Claude Island reads on-screen text from VS Code via the macOS Accessibility API, **only** to decide whether the session a notification is about is the one you're currently looking at (so it can avoid showing a duplicate).
- Nothing is sent off your machine except the update check described above, which only ever requests `https://api.github.com/repos/<owner>/<repo>/releases/latest` — no data about your sessions, code, or activity is included in that request.
- No analytics, no telemetry, no logging to a remote server.

## Uninstall

```bash
rm -f ~/.local/bin/claude-island
rm -rf ~/.claude-island
```

Then remove the hook entries you merged into `~/.claude/settings.json`.

## License

Not yet finalized — treat this repo as "all rights reserved, source visible" until a `LICENSE` file is added.

## Version history

### v0.9.0 — auto-update check
- Background, throttled (~12h) check against GitHub Releases for a newer version; result cached locally since each hook invocation is a fresh short-lived process, not a daemon.
- `claude-island --check-update` for an on-demand, non-throttled check from the terminal.
- A small "vX.Y.Z mevcut" pill appears on non-permission cards when an update is available.
- Updating is always a local rebuild (`git pull && ./install.sh`) — consistent with how the initial install avoids needing a paid Developer ID certificate.
- README rewritten: trademark/independence disclaimer, install/hook-registration/update/privacy/uninstall sections.

### v0.8.2 — 10s auto-dismiss
- Auto-dismiss delay bumped from 7.5s to a fixed 10s for completed/error/notification/working/waiting states. Permission/question cards still stay until you act.

### v0.8.1 — longer auto-dismiss
- Auto-dismiss delay for completed/error/notification/working/waiting states unified to 7.5s (previously 4.2–6.0s depending on state). Permission/question cards are unaffected — they still stay until you act.

### v0.8.0 — multi-session labeling + smarter suppression
- Every card now shows which session it belongs to: a small "📁 project · 📄 file · #session" line under the message, sourced from each hook's own `session_id`/`cwd`/`file_path`.
- Suppression logic reworked for multiple concurrent sessions:
  - If a notification belongs to a different project/workspace than the one frontmost in VS Code, it's never suppressed — a background project keeps notifying you even while you're looking at another one.
  - If it belongs to the *same* project (VS Code's Claude Code sidebar can list several sessions in one window), a distinctive snippet of the hook's own message is matched against what's actually on screen. Only the session whose content is visibly showing gets suppressed; sibling sessions in the same window still notify.
  - Falls back to the old "some Claude chat is open" heuristic when a hook's message is too short/generic to fingerprint (older hook scripts, or boilerplate notifications).
- The question hook now sends the actual question text instead of a generic "Choose an answer" placeholder, both for display and as the fingerprint used above.

### v0.7.3 — display fit + border cleanup
- On non-notched/external displays, the compact black Island is now flush with the physical top edge (`screen.frame.maxY`).
- The previous 6 pt top gap on non-notched displays has been removed.
- Expanded permission/status/question views no longer draw an accent-colored outer stroke.
- Expanded AppKit window shadow is disabled as well, preventing any colored/gray halo around the card.
- 14-inch MacBook Pro compact geometry remains 325 × 74 pt (37 pt hardware notch + 37 pt visible extension).
- Claude Code chat suppression, native-answer auto-dismiss, Allow/Deny, question answers, close button, and Go to Claude Code behavior are preserved.

## Testing

> **Note:** Copy the commands below exactly. If your terminal shows a `dquote>` prompt after pasting, a quote character got dropped or converted to a "smart quote" during copy — press `Ctrl+C` to cancel the line, then retype/paste it again (macOS System Settings → Keyboard → Text Input → Edit → turn off "Smart Quotes" if this keeps happening).

```bash
~/.local/bin/claude-island --force-show --state completed --title "Done!" --message "Everything is ready"
~/.local/bin/claude-island --force-show --state waiting --title "Still cooking" --message "Tests are running in the background"
~/.local/bin/claude-island --force-show --state error --title "Oops" --message "Something broke"
~/.local/bin/claude-island --force-show --state permission --title "Permission needed" --tool "Bash" --message "Verify download completion"
```
