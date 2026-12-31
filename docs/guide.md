# Sprig guide

Everything Sprig does, in detail. For a short introduction see the [README](../README.md).

## Features

- **Log view with a commit graph**: lanes are colour-coded, merges have hollow nodes, and HEAD has a halo. Branch, remote and tag badges appear inline. A local branch that matches its upstream shows as one badge with a cloud icon, and ahead/behind counts (↑2 ↓1) are shown next to it.
- **Uncommitted changes row** at the top of the graph, as in TortoiseGit, with an inline **Commit…** button.
- **Three-pane layout** with draggable splitters: commit list on top, commit details and changed files bottom-left, diff bottom-right.
- **Diff viewer**: unified or side-by-side, with word-level highlighting of changed parts, line numbers, and a "whole file" toggle. With the whole file shown, marks along the scroll bar show where the changes are: red on the left for removed lines, green on the right for added ones, and both for changed ones. Large diffs are virtualised. Side by side, drag the divider to make one version wider, or double-click it to make them even; Sprig remembers its position and which view you used. Code is colored by its syntax in about 55 languages, going by the file name; the palette button turns that off. **Full view** gives the diff the whole page and steps through the changed files.
- **Sidebar** listing branches (the current one first), remotes (grouped), tags (newest version first) and stashes, with a filter. Click a ref to jump to its commit, double-click a branch to check it out, right-click for more actions. Click a remote's name to collapse its branches. A section longer than the row limit (15 by default; change it with the gear button in the tab bar, 0 = no limit) scrolls in its own box, with **Show all** to expand it.
- **Release notes**: double-click a tag in the sidebar, or right-click it anywhere and choose **Release notes…**, to read the message of an annotated tag as formatted text. The arrows step to the older or newer release, and **Copy** takes the Markdown. A plain tag has no message, so the menu item is greyed out.
- **Context menus** on commits: checkout, create branch or tag, merge, rebase, cherry-pick, revert, reset (soft/mixed/hard), copy hash or message.
- **Daily actions**: commit (pick files, amend, Commit & Push), fetch, pull, push (publishes new branches with `-u`), stash push/pop/apply/drop, discard changes, and abort a merge, rebase, cherry-pick or revert.
- **Amend**: right-click the newest commit, or the **Commit** button, and choose **Amend** to change its message, or tick files to add them to it. It works without local changes too. If the commit was already pushed, **Amend & Push** offers a force push with lease.
- **Force push**: right-click the **Push** button or the current branch. **With lease** refuses to overwrite commits pushed since your last fetch; plain **Force push** overwrites whatever is there. Both ask first.
- **Remotes**: the gear on the sidebar's Remotes header opens a list of remotes, where you can add, edit (name, URL and an optional separate push URL), fetch or remove them. Right-click a remote in the sidebar for the same actions. If you fetch or push in a repo with no remotes, Sprig asks for one first, so a new repo can be published in one go. Pasting a whole `git clone …` command works too.
- **Branch view menu** (toolbar, like TortoiseGit's log view options): current branch / all branches / chosen branches, include remotes or tags, first parent only, hide merges, compressed graph, label toggles. Saved per repo. Right-click a branch → "Show only this branch in log".
- **Search** as you type, with options for which fields to search (message, author, hash, branches and tags, changed paths), regex, match case, and an author-date range (From/To, or the last 7 days, 30 days or year).
- **Compare revisions**: Ctrl+click (or Shift+click) a second commit to diff the two. Right-click a commit for "Compare with working tree", "Compare with HEAD", or compare with the previously selected commit.
- **File history and blame**: right-click a file and choose "Show history of this file" (optionally following renames). The log narrows to that file and the graph stays connected. **Blame** shows who changed each line, colour-coded by age. Click a line to see its commit, double-click to jump to it in the log, or "Blame before this change" to step back through history.
- **Open or save any version**: "Open this version" or "Open previous version" opens the file in its default app (KiCad, a PDF viewer and so on), and "Save this version as…" saves a copy. Double-clicking a file opens it. The **⋮** menu above the diff has the same actions.
- **Conflict resolution**: conflicted files get *Merge tool*, *Use mine*, *Use theirs*, *Edit file* and *Mark resolved* buttons. The merge tool is your `merge.tool`, or the first of Meld, KDiff3 or TortoiseGitMerge that's installed. **Continue** finishes a rebase, cherry-pick or revert, and **Abort** cancels it.
- **Reflog** (toolbar button) lists where HEAD or a branch has been. Right-click an entry to create a branch there, check it out or reset to it, so you can get commits back after a bad reset or rebase.
- **Tabs** for multiple repositories, restored on restart. The start page (and the **+** tab button) has recent repos, Open, **Create** (`git init` in any folder; the first commit is reviewed: Sprig detects the project types — Flutter, Node, Python, C/CMake, embedded firmware, KiCad, Rust, Go, Java, .NET, Unity, LaTeX — drafts a `.gitignore`, leaves out files over 25 MB, and shows live what will be committed vs ignored) and Clone. The **+** button and a right-click anywhere on the tab line also list recently viewed repositories (most recent first; switching tabs counts as viewing), so a closed tab is one click away.
- **Collections**: a named set of repositories that opens as a group of tabs. Drag a tab onto a collection's chip, right-click a tab and choose **Add to collection…**, or use **New collection from open tabs…** in the **+** menu. Open a collection from the **+** menu, the tab line's right-click menu or the start page. On the tab bar a group is a colored chip followed by its tabs, which a line in the same color underlines. Click the chip to hide or show the tabs. Right-click it to rename the collection, change its color, reopen repos you closed, close or ungroup the tabs, or delete the collection. Closing one tab keeps it in the collection, and groups (hidden or not) are restored on restart.
- **Build** (toolbar button, shown for repositories with a `.release.json`): a release build (checks, version, release notes, annotated tag, build, deploy and push, one step at a time) or an intermediate build (build and deploy only). The badge counts the commits since the last release. You can also right-click a branch and choose **Build…**, or **Checkout and build…** for one that isn't checked out. See [Releasing from Sprig](#releasing-from-sprig).
- **Tickets** (the **Git | Tickets | Files** switch at the left of the toolbar; the badge counts the open ones): shows the repository's tickets in place of the log, with a list and the selected ticket. The toolbar and the left panel change with the mode. Tickets are Markdown files in `.tickets/` that you commit with the code, or the issues of a GitHub repository or a Jira project. A ticket id in a commit message is a chip that opens the ticket, **Start work** makes a branch named after it, and each ticket lists the commits and branches that mention it. See [Tickets](#tickets).
- **Files** (the same switch): shows the files of the checked-out branch, with the folders on the left and the selected file on the right, colored by its syntax. The files are the ones on your disk, so uncommitted edits show, new files are listed and ignored ones are not; changed files have the same badge as in the log. The filter box finds files by any part of their path. Right-click a file, or use the **⋮** button above it, for its history or blame, to open it or its folder, or to copy its path. The view is read-only and is read again with the rest of the repository, such as when you come back to Sprig's window. Binary files and files over 2 MB aren't shown; **Open** opens them in their default app. Markdown files are shown as formatted text, with tables, images, links and Mermaid diagrams; the **<>** button shows the source. A link to another file in the repository opens it here, and a web link opens in your browser. Images on the web aren't fetched; their description is shown instead. A code block marked `mermaid` is drawn as a diagram here and in tickets, release notes and notes, without a browser or a connection; the button in its corner shows it larger, where you scroll to zoom and drag to move. One with a mistake, or over 10,000 characters, is shown as code with the reason.
- **Notes** (toolbar button): shows the `TODO.md` in the root of the repository as formatted text, for ideas and status that don't belong in a ticket. Click a check box to tick it, or a heading, list item or paragraph to edit its Markdown in place. `Enter` in a list item starts the next one, and a piece you leave blank is removed. Every finished edit is saved, and only the lines you changed are written differently. The **<>** button edits the whole file as text, which is saved when you switch back or close the window. The file is like any other in the repository: commit it to share it, and note that each branch has its own version. If several repositories share a `TODO.md` in a folder above them, Sprig offers it when the repository has none of its own; the folder button chooses any other file, or goes back to the repository's own. Sprig remembers the choice per repository on your computer.
- **Drag and drop**: drop a folder (or a file in a repository) onto the window to open its repository in a new tab, or switch to it if it's already open.
- **Auto-refresh** when `.git` changes or the window regains focus.
- **Window position**: on Windows, Sprig reopens on the monitor, and at the position and size, where you left it.
- Light, dark and system themes.

## Keyboard

| Key | Action |
| --- | --- |
| `F5` / `Ctrl+R` | Refresh |
| `Ctrl+1` / `Ctrl+2` / `Ctrl+3` | Git / Tickets / Files |
| `Ctrl+4` | Notes |
| `Ctrl+F` | Search the log or the tickets, or filter the files |
| `Ctrl+K` | Commit |
| `Ctrl+Shift+K` | Push |
| `Ctrl+T` | Pull |
| `Ctrl+Shift+T` | Fetch |
| `↑ ↓ PgUp PgDn Home End` | Move through commits |
| `Alt+↑` / `Alt+↓` (in the diff's full view) | Previous / next changed file |
| `Esc` (in the diff's full view) | Back to the log |
| `Ctrl+Enter` (in the commit dialog) | Commit |
| `Enter` / `Shift+Enter` (in a list item of the notes) | Next item / new line |
| `Ctrl+Enter` / `Esc` (in the notes) | Finish / drop the edit |
| `Ctrl`/`Shift`+click a commit | Compare it with the selected commit |
| Double-click a changed file | Open that version |
| Middle-click a tab | Close it |
| Middle-click a collection's chip | Close all of its tabs |

## Running

Requirements: Flutter 3.50 or later, and `git` on your `PATH`. On Linux you also need the GTK desktop toolchain (`clang cmake ninja-build libgtk-3-dev`).

```bash
flutter run -d linux            # or windows / macos
flutter build linux --release   # binary in build/linux/x64/release/bundle/sprig
./build/linux/x64/release/bundle/sprig /path/to/repo   # open a repository directly
```

## Releases

GitHub can build the packages for you. When a `v*` tag is pushed, the **Release packages** workflow (`.github/workflows/release.yml`) builds the Windows installer and zip and the Linux package, checks that each one installs and starts, and attaches them to the tag's release, or to a new draft with the tag's notes if there is none. To build a tag again, open **Actions > Release packages > Run workflow** and enter it.

The same workflow builds the packages as a check for every pull request and every merge to `main`, without attaching them to a release; they can be downloaded from the run's page. The **Tests** workflow (`.github/workflows/tests.yml`) runs `flutter analyze` and `flutter test` at the same times, on Linux and Windows. Changes to documentation alone start neither.

To build them yourself: each is built on the platform it targets (Flutter can't cross-compile). From the repo root, run `build.cmd` on Windows or `./build.sh` on Linux; each runs that platform's packaging script below.

**Linux x64:**

```bash
./build.sh                          # runs scripts/package_linux.sh -> dist/sprig-<version>-linux-x64.tar.gz
tar xzf dist/sprig-*-linux-x64.tar.gz -C /tmp && /tmp/sprig-*-linux-x64/install.sh
```

`build.sh` also deploys the app to `_deploy/sprig`, replacing the copy there (close Sprig if it is running from that folder). Run `scripts/package_linux.sh --deploy-to <folder>` to deploy somewhere else, or without `--deploy-to` to only build the archive.

`install.sh` installs for the current user without root: the app goes in `~/.local/opt/sprig`, a `sprig` launcher in `~/.local/bin`, and a menu entry with an icon. `uninstall.sh` removes them.

**Windows x64:** on a Windows PC with Flutter, Visual Studio 2022 ("Desktop development with C++") and Git for Windows, run this from the repo root:

```powershell
.\build.cmd   # runs scripts\package_windows.ps1 -> dist\sprig-<version>-windows-x64.zip and …-setup.exe
```

The installer (`scripts\sprig.iss`) needs [Inno Setup](https://jrsoftware.org/isinfo.php) 6.3 or later: `winget install JRSoftware.InnoSetup`. Without it, the script warns and builds only the zip; with `-RequireInstaller`, as in `.release.json`, it stops instead.

Flutter doesn't have to be on `PATH`: the script also looks in `FLUTTER_ROOT` and the usual install folders (`C:\_dev\flutter`, `C:\flutter`, `C:\src\flutter`, `%USERPROFILE%\flutter`, …). Otherwise point it at the SDK with `.\build.cmd -Flutter C:\path\to\flutter`.

`build.cmd` also deploys the unzipped app to `_deploy\sprig`, replacing the copy there (close Sprig if it is running from that folder). Run `scripts\package_windows.ps1 -DeployTo <folder>` to deploy somewhere else, or without `-DeployTo` to only build the zip.

Run `sprig-<version>-windows-x64-setup.exe` to install Sprig. It asks who to install for:

- **Install for me only** (recommended): the app goes in `%LOCALAPPDATA%\Programs\Sprig`, without admin rights.
- **Install for all users**: the app goes in `C:\Program Files\Sprig`, which needs admin rights.

Either way you get a Start menu entry and, if you want them, a desktop shortcut and the `sprig` command on `PATH`. Running a newer installer updates Sprig in place without asking again; to switch between the two, uninstall it first. For a silent install to Program Files, run the installer with `/VERYSILENT /ALLUSERS` from an elevated prompt. **Settings > Apps** removes it; your settings are kept either way. The installer isn't signed, so SmartScreen may warn about it: choose **More info**, then **Run anyway**.

Or, without installing, unzip the archive anywhere and run `sprig.exe`. The Visual C++ runtime DLLs are bundled. Git for Windows must be installed on the PC that runs Sprig.

Both packaging scripts take the version from the last `v*` tag, and the build number from the commits since it, so the title bar reads `Sprig 0.1.0` for a release and `Sprig 0.1.0+3` three commits after it. `version:` in `pubspec.yaml` is used only when there is no tag yet.

## Releasing from Sprig

A repository with a `.release.json` in its root gets a **Build** button in the toolbar. To create or change one, open **Settings** (the gear in the tab bar) with the repository's tab active and choose **Set up releases…** or **Edit release settings…**; the Build dialog has the same editor behind its settings button. A new setup starts from what is in the repository: a `pubspec.yaml`, `package.json`, `Cargo.toml` or `CMakeLists.txt` version, `build.cmd` / `build.sh`, and a `_deploy/` folder target. Saving writes `.release.json`, which you commit like any other file; a repository that only has deploytool's `.releaser` is converted.

The Build dialog offers a **Release build** or an **Intermediate build**. A release build walks through seven steps:

1. **Checks**: the branch is one of `releaseBranches`, there are no uncommitted changes (apart from `allowedDirtyPaths`), the branch isn't behind its upstream, and the version file matches. The file's `instructions` are listed as a checklist.
2. **Version**: Patch, Minor or Major from the last tag, or type one. If `pubspec.yaml` (the `versionFile`) has another version, one click updates and commits it.
3. **Release notes**: the commits since the last tag, merges left out, with version bumps, CI and test commits unticked. **Group by type** sorts conventional commits into New, Fixes and so on; **Draft with AI** writes them from the commits (see below). The notes stay editable.
4. **Tag**: an annotated tag on HEAD with the notes as its message. It stays local until the push step, so a failed build can still be undone (closing the dialog offers to delete it).
5. **Build**: runs this platform's build command in the repo root and shows its output. **Cancel** stops it and everything it started.
6. **Deploy**: copies the newest file matching each artifact, renamed like `sprig-v0.3.0-0-main-ab12cd3-20261217-windows-x64.zip`, to each ticked target, with the notes beside it as `…_notes.md`.
7. **Push**: pushes the branch and the tag together.

An intermediate build runs only the checks, build and deploy steps, on what is in the working tree, with no version change, tag or push. It is numbered after the last release, like `v0.3.0.4`, where the last number is the commits since that tag as `git describe` counts them, merges included. A build script that stamps its version from `git describe` produces the same number. Building again without a new commit keeps the number.

Sprig's own [`.release.json`](../.release.json) is a working example:

```json
{
  "build": { "windows": "powershell -NoProfile -ExecutionPolicy Bypass -File scripts\\package_windows.ps1", "linux": "bash scripts/package_linux.sh" },
  "releaseBranches": ["main"],
  "allowedDirtyPaths": ["dist/"],
  "versionFile": { "path": "pubspec.yaml", "pattern": "^version:\\s*([^+\\s]+)" },
  "artifacts": [{ "source": "dist/sprig-*-windows-x64.zip", "suffix": "windows-x64", "platform": "windows" }],
  "targets": [
    { "type": "folder", "name": "Local", "path": "_deploy/" },
    { "type": "folder", "name": "Shared drive", "path": "G:/Shared drives/Releases/Sprig", "enabled": false }
  ],
  "instructions": ["Things to check by hand"],
  "notesInstructions": ["Guidance for whoever writes the notes"]
}
```

- `build` can also be a single command for every platform (`"build": "make"`), and `artifacts` without a `platform` apply everywhere. Patterns take `*`, `**` and `?`.
- `deployName` picks the parts of the deployed names (`includeTag`, `includeCommitCount`, `includeBranch`, `includeShortSha`, `includeDate`, all on by default); `tagPrefix` defaults to `v`.
- A `folder` target takes any folder: a relative path is taken from the repo root, and `~`, `%NAME%` and `${NAME}` are expanded. Synced folders such as **Google Drive for desktop** (`G:\My Drive\…` or `G:\Shared drives\…`) and network shares work as folders. Where a folder differs between computers, type it in the Deploy step: Sprig remembers it for that repository on that computer, and `.release.json` stays as it is.
- Targets are typed so others can be added later. Publishing to GitHub or GitLab releases (through `gh` / `glab`) or to Bitbucket Downloads (through its REST API) would each be a new `type`, run after the push step because they need the tag on the server. Today a target of an unknown type is listed but can't be ticked.
- deploytool's `.releaser` is read when a repository has no `.release.json`.

**AI drafts** are set up under **Settings → Release notes AI**, which sends the commit messages of the release to the provider you choose:

| Provider | Without a key or address in Settings | Default model |
| --- | --- | --- |
| Claude (Anthropic) | `ANTHROPIC_API_KEY`, or a sign-in made with the `ant` command-line tool (`ant auth login`, a Claude Console account) | `claude-opus-5-5` |
| ChatGPT (OpenAI) | `OPENAI_API_KEY` | `gpt-6.2-sol` |
| Gemini (Google) | `GEMINI_API_KEY` or `GOOGLE_API_KEY` | `gemini-helium` |
| Ollama | `http://127.0.0.1:11434`, Ollama on this computer | the first one installed |

Each provider keeps its own key and model. Keys typed in Settings are saved unencrypted in Sprig's settings file. API use is billed by the provider, apart from any chat subscription such as Claude Pro or ChatGPT Plus. On Gemini's free tier, Google may use what is sent to improve its products. With Ollama and a model that runs on your own server, nothing leaves it.

Settings tests the key or address when you enter it (and with **Test**) by asking for its models, which costs nothing, and lists them in the **Model** menu. Models that can't write notes are left out: by what the provider says about them, or for OpenAI, which doesn't say, by name. Another provider is a new `NotesWriter` in `lib/release/writers` and an entry in `AiSettings.providers`.

## Tickets

The **Git | Tickets | Files** switch at the left of the toolbar (`Ctrl+1` and `Ctrl+2` for the first two) goes between the log and the repository's tickets. Clicking a commit or branch on a ticket also goes to the log. In Tickets mode the toolbar has **New ticket** and the ticket search, the left panel picks which tickets are listed, and the Git side of the switch counts uncommitted files. Fetch, pull, push and commit, with their shortcuts, are in Git mode. **New ticket** asks for a title, a type (task, bug or feature), an assignee (your `git config user.name` by default), labels and a description. The left panel lists tickets that are open or in progress, yours only, or all of them, and the search filters as you type.

Each ticket is one Markdown file in `.tickets/`, so tickets are committed, pushed, branched and merged with the code, read fine on the git host, and can be edited by hand:

```markdown
---
id: T-12
title: Blame view loses its scroll position on refresh
status: in-progress
type: bug
assignee: Sam Lee
labels: [ui, blame]
created: 2026-12-20
---

Steps to reproduce, in Markdown.

## Comments

### Sam Lee, 2026-12-21 14:05

Happens only with "whole file" on.
```

- `status` is `open`, `in-progress` or `done`. Fields Sprig doesn't know (a `priority:` you add by hand, say) are kept when it saves the file. The file keeps its name when the title changes.
- Sprig never commits a ticket by itself: a new or edited ticket is an uncommitted change like any other file and can go in the same commit as the code. **Commit tickets…** in the Tickets view commits the changes in `.tickets/` and nothing else.
- **In the log**, the id of a known ticket in a commit message is a chip in the ticket's status color. Hover it for the title, click it to open the ticket. A branch named after a ticket has **Open ticket** in its right-click menu.
- **Start work** creates `feature/T-12-<title>` (`bugfix/…` for a bug) at HEAD, switches to it and moves an open ticket to In progress. If the branch exists, it switches to it.
- **Branches and commits** on a ticket lists the branches named after it and the commits on any branch whose message mentions its id. Commits that only change ticket files are left out. Click one to see it in the log.
- **Numbering** is `T-1`, `T-2`, … A new ticket gets a number above every ticket on any branch this clone has, deleted ones included. Two people can still each create the same number on branches that haven't met; after the merge Sprig shows a warning with **Renumber the newer**. Commits that mention the old id keep pointing at the ticket that kept it.
- A ticket created on a branch is only on that branch until it is merged, like any other file.

### GitHub

A repository can use its GitHub issues as tickets. The gear in the left panel's **Tracker** section (or **Use GitHub or Jira instead…** when there are no tickets yet) opens **Ticket tracker**: pick GitHub, and Sprig fills in the repository from the remotes (`upstream` first, then `origin`). **Test connection** checks it before anything is saved.

- The repository goes in `.tickets.json` in the repository's root, which you commit so everyone uses the same tracker:

  ```json
  { "provider": "github", "repo": "owner/name" }
  ```

- **Signing in**: Sprig uses the GitHub sign-in git already has, from Git Credential Manager, GitHub CLI or another credential helper. If git has none, **Sign in…** lets the helper open the browser. If you push over SSH, or your helper can't sign in, choose **Use a token instead…** and paste a [GitHub token](https://github.com/settings/personal-access-tokens/new) with the **Issues: Read and write** permission. It is kept where Jira tokens are, and is used before git's sign-in. Sprig sends either only to `api.github.com`.
- **Without a sign-in** you can read the issues of a public repository, but not change them. GitHub then allows 60 requests an hour.
- An issue is `#12` in commit messages, and **Start work** makes `feature/12-<title>` (`bugfix/…` for a bug). "pull request #12" and "owner/other#12" aren't taken for issues of this repository.
- **Status**: GitHub issues are only open or closed, so one with the label `in progress` counts as in progress. Sprig adds that label to the repository the first time it is needed, and takes it off an issue that is closed or moved back to open. An issue can be closed as done or as not planned.
- **Type** comes from the labels `bug` and `enhancement` (or `feature`), or from the issue's own type where an organization uses those.
- Changing labels or the assignee needs triage or write access to the repository; anyone signed in can add issues and comments.
- The list shows the 100 most recently updated issues and, in a bigger repository, up to 500 open ones (fewer where many pull requests are open, as GitHub counts those too). Sprig doesn't delete issues.
- Only github.com is supported; GitHub Enterprise Server is not.

### Jira

A repository can use a Jira Cloud project instead of local files. The gear in the left panel's **Tracker** section (or **Use GitHub or Jira instead…** when there are no tickets yet) opens **Ticket tracker**: pick Jira, enter the site (`https://yourcompany.atlassian.net`) and the project key, then your Atlassian email and an [API token](https://id.atlassian.com/manage-profile/security/api-tokens). **Test connection** checks the sign-in and the project before anything is saved.

- **Copy the settings of another repository…** in the dialog lists the Jira settings of the other repositories Sprig knows (open tabs and recent ones) and fills the form from the one you pick, for when several repositories share a project or a site. The sign-in is kept per site, so one saved for that site is used here too.
- The site, project and an optional JQL filter go in `.tickets.json` in the repository's root, which you commit so everyone on the repository uses the same tracker:

  ```json
  { "provider": "jira", "site": "https://yourcompany.atlassian.net", "project": "SPRIG" }
  ```

- Your sign-in stays on your computer: the email in Sprig's settings, the token in Windows Credential Manager (listed there as "Sprig: jira:<site>"), or on Linux in the system keyring through `secret-tool` (package `libsecret-tools`). Where there is no keyring the token is kept unencrypted in Sprig's settings file, and the dialog says so. The token is only ever sent over https.
- Either kind of API token works. One made with **Create API token** (without scopes) needs nothing more. One made with **Create API token with scopes** needs Jira's `read:jira-work` (list and show issues), `write:jira-work` (create and change them) and `read:jira-user` (tell Sprig who you are). Atlassian only accepts a token with scopes through its API gateway, so when the site refuses a token Sprig tries `api.atlassian.com` for the same site, and keeps using it once that has worked. Tokens last at most a year; when one expires, the view says the sign-in was refused and the dialog takes a new one.
- The project has to exist in Jira already. For a key Jira doesn't know (or a project you can't see), Sprig says so and what to do: create a project with that key in Jira, or choose **Local files** for the repository.
- The list shows the project's 300 most recently updated issues, or what the JQL filter selects, and is fetched again every few minutes, when you open the view, and with the toolbar's refresh button. Nothing is written to the repository.
- Everything above works the same: chips for `SPRIG-12` in commit messages, **Start work** (`feature/SPRIG-12-<summary>`, `bugfix/…` for a Bug), the branches and commits of a ticket, comments. **Open in Jira** in a ticket's menu shows it in the browser.
- **Sprints**: where the project's issues are in sprints, the left panel lists them: all sprints, the running sprint, any one sprint, or issues not in a sprint. Finished sprints are folded away. It combines with Open / Mine / All and the text filter. The running sprint is always listed in full, even where its issues aren't among the 300 most recently updated (not with a JQL filter of your own, which lists exactly what it selects). A ticket shows the sprint it is in. Sprig doesn't move issues between sprints.
- The status button lists the statuses Jira's workflow allows from where the issue is. Colors follow Jira's three status categories (to do, in progress, done).
- A new issue gets one of the project's issue types and can be assigned to you. Sprig doesn't set other fields, so a project that requires more on creation will refuse it with Jira's message; create such issues in Jira. Sprig doesn't delete Jira issues.
- Descriptions and comments are converted between Jira's rich text and Markdown. A description with something Markdown here can't hold (a table, an image, a panel, a mention) is shown with a placeholder and can't be edited in Sprig, so that saving never drops it. An edit sends only the fields you changed.
- Only Jira Cloud is supported (email and API token); Jira Data Center is not.
- Switching a repository to Jira leaves its local tickets in `.tickets/`, where they are no longer shown. Choosing **Local files** again removes `.tickets.json` and shows them.

GitLab issues could be added behind the same interface (`TicketStore` in `lib/tickets/store.dart`).

## Design

Sprig runs the `git` CLI for everything (`lib/git/repository.dart`), so it uses your own config, hooks, credential helpers and SSH agent. `GIT_TERMINAL_PROMPT=0` makes sure a remote that needs a password fails with a clear error instead of hanging.

| Path | What |
| --- | --- |
| `lib/git/` | Models and the git CLI wrapper and parsers |
| `lib/graph/lanes.dart` | Lane assignment for the commit graph |
| `lib/tickets/` | Ticket model, the stores (files in `.tickets/`, GitHub, Jira) and the Jira rich-text converter |
| `lib/files/` | The Files view: the folder tree, reading a file from disk, and what is open and selected |
| `lib/notes/` | `TODO.md`: splitting Markdown into the pieces that are edited, and saving the file |
| `lib/secrets.dart` | Where API tokens are kept: Windows Credential Manager, the Linux keyring, or the settings file |
| `lib/repo_controller.dart` | Per-repo state: log, refs, selection, diff loading |
| `lib/ui/diagram_view.dart` | Mermaid diagrams, for a code block marked `mermaid` |
| `lib/ui/markdown_view.dart` | Markdown as formatted text, for files, tickets, release notes and notes |
| `lib/syntax.dart` | The colors of code in diffs: which language a file is, and what each part of a line is |
| `lib/ui/` | Widgets: commit list, graph painter, sidebar, details, diff, dialogs, menus |

Run the tests with `flutter test`. They cover the lane algorithm and parsers, plus integration tests against a real temporary repository.
