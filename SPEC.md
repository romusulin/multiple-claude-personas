# Claude Personas (multiple-claude-personas) — spec

A small macOS app that lets one person use several Claude accounts on one Mac at the
same time: each account ("profile") gets its own Claude Desktop window and its own
Claude Code configuration, launched from a menu-bar icon or from Applications.

Status: v1.

## 1. Problem

- Claude Desktop supports one signed-in account per installation.
- Claude Code (CLI) supports one account per config directory (`~/.claude` by default).
- We want personal and work accounts side by side, with separate logins, chats,
  session history and MCP servers, without logging out and in.

## 2. How isolation works

Two independent mechanisms:

| Layer | Mechanism | Isolates |
|---|---|---|
| Claude Desktop (chat + Code tab UI) | Electron flag `--user-data-dir=<dir>` and a new app instance | Desktop login, chats, settings, connectors, `claude_desktop_config.json` |
| Claude Code (CLI and the Desktop Code tab's engine) | Environment variable `CLAUDE_CONFIG_DIR=<dir>` | Claude Code login, `.claude.json` (local/user MCP servers), settings, history, plugins, `CLAUDE.md` |

The default profile uses neither: plain Claude Desktop and `~/.claude`. Every other
profile sets both.

Project-level files (`<repo>/.mcp.json`, `<repo>/.claude/`) are shared by all profiles
by design.

## 3. Goals and non-goals

Goals

- G1. Launch or focus each profile's Claude Desktop instance, side by side.
- G2. Open a Terminal running Claude Code under a profile, in home or a chosen folder.
- G3. Show which profiles' Desktop instances are running; quit one.
- G4. Add profiles from the UI; edit profiles as a plain JSON file.
- G5. Live in the menu bar, launch from /Applications, optionally at login.
- G6. No dependencies beyond macOS and Xcode Command Line Tools. No SwiftUI.

Non-goals (v1)

- Usage/limit meters. These would require decrypting Desktop's stored login from the
  Keychain and calling undocumented endpoints. Fragile; excluded deliberately.
- Syncing MCP servers or settings between profiles.
- Windows/Linux.
- Modifying, patching or re-signing Claude.app.

## 4. User interface

### Menu-bar item

Icon: original artwork drawn in code, the app icon's two overlapping account discs as
a one-colour template image (adapts to light/dark menu bar).

Menu (rebuilt every time it opens, so running state is always current):

```
Claude Personas
─────────────
● Personal (default)        ▸  Open Claude Desktop | Focus Claude Desktop
○ Work                      ▸  Claude Code in Terminal
                               Claude Code in Folder…
                               Recent folders ▸
                               ─────
                               Quit Claude Desktop          (only when running)
                               Show Config Folders in Finder
                               Remove Profile…              (not for default)
─────────────
Restart All to Update Claude…                              (only when an update waits)
─────────────
Add Profile…
Edit profiles.json
Reload Profiles
─────────────
✓ Launch at Login
About Claude Personas
Quit Claude Personas      ⌘Q
```

● green = this profile's Desktop instance is running, ○ = not running.

### Applications

`Claude Personas.app` in `/Applications`. Launching it starts the menu-bar item. It has
no Dock icon (`LSUIElement`). Launching it again while running is harmless.

### App icon

Original artwork, generated at build time by `scripts/make_icon.swift`: a dark rounded
macOS-style square with two overlapping account discs, one teal and one orange, each
holding a profile silhouette, and two arrows switching between them. Not derived from
the Claude logo.

## 5. Behaviour

### 5.1 Locating Claude Desktop

1. `NSWorkspace.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")`
2. Fallback: `claudeAppPath` from config (default `/Applications/Claude.app`).
3. If neither exists: alert "Claude Desktop not found" with the path tried.

### 5.2 Running-instance detection

Run `ps -xww -U <current uid> -o pid=,command=` (only the current user's processes). A process is a Claude Desktop **main** process when its
command starts with `<Claude.app>/Contents/MacOS/` and contains no `--type=` (Electron
helpers carry `--type=renderer|gpu-process|utility`). Its profile is determined by
`--user-data-dir=<path>`:

- no flag → the default profile;
- flag → the profile whose expanded `desktopDataDir` equals the path.

### 5.3 Open / focus Claude Desktop

- If the profile's main process is running → activate it (`NSRunningApplication.activate`).
- Otherwise launch with `NSWorkspace.openApplication(at:configuration:)`:
  - `createsNewApplicationInstance = true` (always — otherwise macOS would focus
    whatever Claude instance is already open, possibly another profile);
  - every profile: the environment is the current one without any inherited
    `CLAUDE*` or `ANTHROPIC_*` variables, so account settings never leak across;
  - non-default profile: `arguments = ["--user-data-dir=<desktopDataDir>"]`,
    and `CLAUDE_CONFIG_DIR=<claudeConfigDir>` is added to the environment;
  - the data and config directories are created first if missing.
- First launch of a new profile shows Claude's sign-in screen; the user signs in with
  that profile's account. Tip shown in the Add Profile dialog: use a private browser
  window for sign-in so the browser's current Claude session isn't reused.

### 5.4 Quit Claude Desktop (per profile)

`NSRunningApplication.terminate()` on that profile's main process.

### 5.4.1 Restart all to update

Claude's installer (Squirrel's `ShipIt`) runs from the moment an update is downloaded,
but installs only once every Claude instance has quit. Claude also quits an idle
instance to update; with another profile open, that instance then stays closed.

- The item is shown while an instance and a `ShipIt com.anthropic.claudefordesktop.ShipIt`
  process are both running.
- After confirmation: remember the running profiles, `terminate()` them all, wait up to
  60 s for them to quit and up to 180 s for `ShipIt` to be gone, then open the remembered
  profiles that are not already running.
- If an instance does not quit, or the install times out, the profiles are reopened and
  an alert explains it. Nothing is ever force-quit.
- An instance that matches no profile stops the action before anything is quit, because
  it could not be reopened correctly.

### 5.5 Claude Code in Terminal

Write `~/Library/Application Support/Claude Personas/launchers/<id>.command`:

```zsh
#!/bin/zsh
unset -m 'CLAUDE*' 'ANTHROPIC_*'        # the login shell below restores your own
export CLAUDE_PERSONAS_CONFIG_DIR="<dir>"   # these two lines are omitted for the default profile
export CLAUDE_CONFIG_DIR="$CLAUDE_PERSONAS_CONFIG_DIR"
export CLAUDE_PROFILE="<name>"
cd "<folder>"
# non-default profile (default profile: just `claude; exec /bin/zsh -il`):
exec /bin/zsh -il -c 'if [[ $CLAUDE_CONFIG_DIR != "$CLAUDE_PERSONAS_CONFIG_DIR" ]]; then print -u2 "Warning: ..."; fi; export CLAUDE_CONFIG_DIR=$CLAUDE_PERSONAS_CONFIG_DIR; claude; exec /bin/zsh -il'
```

- `zsh -il` loads the user's normal shell setup so `claude` is on `PATH`.
- Startup files may override `CLAUDE_CONFIG_DIR`, so the private copy
  `CLAUDE_PERSONAS_CONFIG_DIR` is re-applied just before `claude` runs (with a warning if
  it had been changed). The trailing shell re-reads the startup files and is left as is.
- Profile ids must match `^[a-z0-9-]+$` (they are used as launcher file names).
- Profile folders are created with mode 0700.
- After Claude Code exits, the user stays in a shell where `CLAUDE_CONFIG_DIR` is still
  set, so running `claude` again uses the same profile.
- The `unset` also keeps an inherited `CLAUDE_CONFIG_DIR` away from the default
  profile.
- Opened with `NSWorkspace.open([script], withApplicationAt: <terminal app>)`. Terminal
  runs `.command` files without needing Automation permission.
- "Claude Code in Folder…" shows an `NSOpenPanel` (folders only). The chosen folder is
  added to the top of `recentFolders` (max 8, de-duplicated, missing folders dropped).

### 5.6 Add / remove profiles

Add Profile… asks for a name (alert with text field). The id is a slug of the name
(`[a-z0-9-]`, unique). Defaults:

- `desktopDataDir = ~/ClaudePersonas/<id>`
- `claudeConfigDir = ~/.claude-<id>`

Both directories are created. If `~/.claude-<id>` already exists (e.g. from an earlier
manual setup), it is reused, so the profile picks up the existing CLI login and MCPs.

Remove Profile… removes the entry from `profiles.json` only. Folders are never deleted
by the app; the confirmation dialog says where they are.

### 5.7 Launch at Login

`SMAppService.mainApp.register() / unregister()`. Checkmark reflects
`SMAppService.mainApp.status == .enabled`. Errors are shown in an alert.

## 6. Configuration

`~/Library/Application Support/Claude Personas/profiles.json`, created on first launch:

```json
{
  "claudeAppPath": "/Applications/Claude.app",
  "terminalApp": "/System/Applications/Utilities/Terminal.app",
  "recentFolders": [],
  "profiles": [
    { "id": "personal", "name": "Personal", "isDefault": true },
    { "id": "work", "name": "Work",
      "desktopDataDir": "~/ClaudePersonas/work",
      "claudeConfigDir": "~/.claude-work" }
  ]
}
```

Rules:

- Exactly one profile has `isDefault: true`; it ignores the two directory fields.
- `~` is expanded. Paths must be absolute after expansion.
- Invalid JSON → alert with the parse error; the app keeps the last good config and
  never overwrites the file.
- `terminalApp` may point to another terminal that opens `.command` files (e.g. iTerm).

## 7. Build and install

Requirements: macOS 13+, Apple silicon or Intel, Xcode Command Line Tools
(`xcode-select --install`).

```
./build.sh            # builds build/Claude Personas.app
./build.sh --dmg      # builds a release DMG in build/
./build.sh --install  # also quits the running copy, installs to /Applications, opens it,
                      # and removes the build copy so search lists the app only once
```

Steps: compile `Sources/main.swift` with `swiftc -O` (AppKit, ServiceManagement), render
the icon set and convert with `iconutil`, copy `Info.plist`, ad-hoc sign with
`codesign -s -`.

## 8. Acceptance tests

| # | Test | Pass when |
|---|---|---|
| A1 | `./build.sh --install` | Exits 0; app in /Applications with the custom icon |
| A2 | Open from Applications/Spotlight | Icon appears in menu bar; no Dock icon |
| A3 | Open menu | Lists Personal and Work with correct running dots |
| A4 | Work → Open Claude Desktop while Personal runs | Second Claude window opens; sign-in screen on first run; Personal unaffected |
| A5 | Open Work again | Focuses existing Work window; no third instance |
| A6 | Personal → Open while only Work runs | Opens a Personal instance, not focus of Work |
| A7 | Work → Claude Code in Terminal | Terminal opens; `echo $CLAUDE_CONFIG_DIR` → `~/.claude-work` path; `claude` starts |
| A8 | Personal → Claude Code in Terminal | `CLAUDE_CONFIG_DIR` empty |
| A9 | Work → Quit Claude Desktop | Only Work instance quits; dot turns ○ |
| A10 | Add Profile "Test" | Entry in JSON, both folders created, appears in menu |
| A11 | Break profiles.json, Reload | Alert shown, menu still works with old config |
| A12 | Launch at Login toggle | Checkmark toggles; item listed in System Settings → Login Items |
| A13 | In Work Desktop Code tab, `/mcp` | Shows the work profile's MCPs, not personal ones (verifies `CLAUDE_CONFIG_DIR` reaches the Code tab) |
| A14 | With two profiles open and an update waiting, Restart All to Update Claude… | Both quit, Claude's version changes, both reopen |

## 9. Known risks

- Claude still quits an idle window to update by itself. This app does not prevent that;
  it only offers the restart that lets the update install.
- Relies on undocumented-but-stable behaviour: Electron's `--user-data-dir` and Claude
  Code's `CLAUDE_CONFIG_DIR`. A Claude update could change either.
- Clicking the original Claude icon in the Dock while another profile runs may focus
  that profile instead of opening the default one. Use the menu instead.
- Browser sign-in can attach to whichever claude.ai account the browser is signed in
  to; use a private window when signing a new profile in.
- If A13 fails, the Desktop Code tab ignores `CLAUDE_CONFIG_DIR` and shares `~/.claude`;
  the CLI isolation is unaffected.
