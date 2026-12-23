# Claude Personas

Run several Claude accounts side by side on one Mac, such as personal and work, each
with its own login, chats, history and MCP servers. No logging out and back in.

Claude Personas is a small menu-bar app. Each account ("persona") gets:

- its own **Claude Desktop** window, running next to the others, and
- its own **Claude Code** setup, opened in Terminal from the menu.

> An independent, unofficial tool. Not made by or affiliated with Anthropic.

## Install

1. Download `Claude-Personas-<version>.dmg` from the
   [latest release](../../releases/latest).
2. Open it and drag **Claude Personas** into **Applications**.
3. Open it once from Applications. A two-people icon appears in the menu bar.

**First launch on macOS:** the app isn't signed with an Apple Developer ID, so macOS
blocks it the first time. Check the download against the SHA-256 listed on the release
page (`shasum -a 256 Claude-Personas-<version>.dmg`), then either:

- open System Settings → Privacy & Security, and click **Open Anyway**, or
- on macOS 14 and earlier, right-click the app in Applications → **Open** → **Open**, or
- run this once in Terminal:

  ```bash
  xattr -cr "/Applications/Claude Personas.app"
  ```

Requires macOS 13 or later, Apple silicon or Intel, and
[Claude Desktop](https://claude.ai/download). Claude Code is optional.

## Use

Click the menu-bar icon:

- **Open Claude Desktop** starts (or focuses) that persona's Claude window. The first
  time, sign in with that persona's account. Tip: use a private browser window for
  the sign-in, so your browser's current Claude login isn't reused.
- **Claude Code in Terminal / in Folder…** opens Terminal with Claude Code running
  under that persona's account.
- **Restart All to Update Claude…** appears when a Claude update is waiting. Claude can
  only install it once every persona's window has quit, so this quits them all, lets the
  update install, and reopens them.
- **Add Profile…** creates a new persona.
- **Edit profiles.json** opens the settings file for manual changes.
- **Launch at Login** starts the app when you log in.

A green dot means that persona's Claude Desktop is running.

**A Claude window closed by itself?** Claude quits an idle window to install an update,
but with another persona still open the install can't start and the window stays closed.
Use **Restart All to Update Claude…** when it appears in the menu.

## How it works

Two standard mechanisms, nothing patched:

| What | How | Kept separate |
|---|---|---|
| Claude Desktop | a new app instance with `--user-data-dir=<folder>` | login, chats, settings, connectors |
| Claude Code | `CLAUDE_CONFIG_DIR=<folder>` | login, MCP servers, settings, history, plugins |

The default persona uses neither, so it is your normal Claude setup. Settings live in
`~/Library/Application Support/Claude Personas/profiles.json`. See [SPEC.md](SPEC.md)
for the full design.

## Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh            # builds build/Claude Personas.app
./build.sh --install  # builds, installs to /Applications and opens it
./build.sh --dmg      # builds and packages build/Claude-Personas-<version>.dmg
```

## License

[MIT](LICENSE)
