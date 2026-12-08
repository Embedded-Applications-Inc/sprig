# Sprig

A modern desktop git client built with Flutter, modelled on the TortoiseGit **Log** dialog and tidied up for everyday work.

![screenshot](screenshot.png)

## Features

- **Log view with a commit graph**: lanes are colour-coded, merges have hollow nodes, and HEAD has a halo. Branch, remote and tag badges appear inline. A local branch that matches its upstream shows as one badge with a cloud icon, and ahead/behind counts (↑2 ↓1) are shown next to it.
- **Uncommitted changes row** at the top of the graph, as in TortoiseGit, with an inline **Commit…** button.
- **Three-pane layout** with draggable splitters: commit list on top, commit details and changed files bottom-left, diff bottom-right.
- **Diff viewer**: unified or side-by-side, with word-level highlighting of changed parts, line numbers, and a "whole file" toggle. Large diffs are virtualised.
- **Sidebar** listing branches, remotes (grouped), tags and stashes, with a filter. Click a ref to jump to its commit, double-click to check it out, right-click for more actions.
- **Context menus** on commits: checkout, create branch or tag, merge, rebase, cherry-pick, revert, reset (soft/mixed/hard), copy hash or message.
- **Daily actions**: commit (pick files, amend, Commit & Push), fetch, pull, push (publishes new branches with `-u`, force-with-lease), stash push/pop/apply/drop, discard changes, and abort a merge, rebase, cherry-pick or revert.
- **Branch view menu** (toolbar, like TortoiseGit's log view options): current branch / all branches / chosen branches, include remotes or tags, first parent only, hide merges, compressed graph, label toggles. Saved per repo. Right-click a branch → "Show only this branch in log".
- **Instant search** over message, author, email, hash and ref names.
- **Tabs** for multiple repositories, restored on restart. The start page (and the **+** tab button) has recent repos, Open, **Create** (`git init` in any folder; the first commit is reviewed: Sprig detects the project types — Flutter, Node, Python, C/CMake, embedded firmware, KiCad, Rust, Go, Java, .NET, Unity, LaTeX — drafts a `.gitignore`, leaves out files over 25 MB, and shows live what will be committed vs ignored) and Clone.
- **Auto-refresh** when `.git` changes or the window regains focus.
- Light, dark and system themes.

## Keyboard

| Key | Action |
| --- | --- |
| `F5` / `Ctrl+R` | Refresh |
| `Ctrl+F` | Search the log |
| `Ctrl+K` | Commit |
| `Ctrl+Shift+K` | Push |
| `Ctrl+T` | Pull |
| `Ctrl+Shift+T` | Fetch |
| `↑ ↓ PgUp PgDn Home End` | Move through commits |
| `Ctrl+Enter` (in the commit dialog) | Commit |
| Middle-click a tab | Close it |

## Running

Requirements: Flutter 3.38 or later, and `git` on your `PATH`. On Linux you also need the GTK desktop toolchain (`clang cmake ninja-build libgtk-3-dev`).

```bash
flutter run -d linux            # or windows / macos
flutter build linux --release   # binary in build/linux/x64/release/bundle/sprig
./build/linux/x64/release/bundle/sprig /path/to/repo   # open a repository directly
```

## Releases

Releases are built on the platform they target (Flutter can't cross-compile).

**Linux x64:**

```bash
./scripts/package_linux.sh          # -> dist/sprig-<version>-linux-x64.tar.gz
tar xzf dist/sprig-*-linux-x64.tar.gz -C /tmp && /tmp/sprig-*-linux-x64/install.sh
```

`install.sh` installs for the current user without root: the app goes in `~/.local/opt/sprig`, a `sprig` launcher in `~/.local/bin`, and a menu entry with an icon. `uninstall.sh` removes them.

**Windows x64:** on a Windows PC with Flutter, Visual Studio 2022 ("Desktop development with C++") and Git for Windows, run this from the repo root:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\package_windows.ps1   # -> dist\sprig-<version>-windows-x64.zip
```

Unzip the archive anywhere and run `sprig.exe`. The Visual C++ runtime DLLs are bundled. Git for Windows must be installed on the PC that runs Sprig.

The version comes from `version:` in `pubspec.yaml`.

## Design

Sprig runs the `git` CLI for everything (`lib/git/repository.dart`), so it uses your own config, hooks, credential helpers and SSH agent. `GIT_TERMINAL_PROMPT=0` makes sure a remote that needs a password fails with a clear error instead of hanging.

| Path | What |
| --- | --- |
| `lib/git/` | Models and the git CLI wrapper and parsers |
| `lib/graph/lanes.dart` | Lane assignment for the commit graph |
| `lib/repo_controller.dart` | Per-repo state: log, refs, selection, diff loading |
| `lib/ui/` | Widgets: commit list, graph painter, sidebar, details, diff, dialogs, menus |

Run the tests with `flutter test`. They cover the lane algorithm and parsers, plus integration tests against a real temporary repository.
