# Contributing to Sprig

Bug reports, ideas and pull requests are welcome. You need a GitHub account, but no permission or access to this repository.

## Report a bug or suggest a feature

Search the [open issues](https://github.com/Embedded-Applications-Inc/sprig/issues) first, then [open a new one](https://github.com/Embedded-Applications-Inc/sprig/issues/new). For a bug, include:

- your Sprig version and operating system, and the output of `git --version`
- the steps that cause it
- what you expected, and what happened instead

Issues are public, so remove tokens and anything private from logs and screenshots.

## Set up the project

You need [Git](https://git-scm.com/downloads) and [Flutter](https://docs.flutter.dev/get-started/install) 3.38 or later, with Dart 3.10.4 or later (`flutter --version` shows both). Follow Flutter's setup for desktop apps on your system. On Linux, the [guide](docs/guide.md#running) lists the packages to install.

1. [Fork the repository](https://github.com/Embedded-Applications-Inc/sprig/fork) on GitHub.
2. Clone your fork and add this repository as `upstream`:

   ```bash
   git clone https://github.com/<your-username>/sprig.git
   cd sprig
   git remote add upstream https://github.com/Embedded-Applications-Inc/sprig.git
   ```

3. Start Sprig:

   ```bash
   flutter run -d windows   # or linux
   ```

The guide's [Design](docs/guide.md#design) section shows where things are in the code.

## Make a change

For anything large, open an issue first so we can agree on the approach before you spend time on it.

1. Start a branch from the latest `main`:

   ```bash
   git fetch upstream
   git switch -c my-change upstream/main
   ```

2. Make the change. Keep it to one topic, and match the style of the code around it. Lines here are longer than `dart format` allows by default, so don't reformat whole files.
3. Add or update tests in `test/`. If users will notice the change, update `docs/guide.md` too.
4. Check your work:

   ```bash
   flutter analyze
   flutter test
   ```

   A pull request also runs these on Linux and Windows and builds the packages, unless it only changes documentation.

### Commit messages

Start the subject with the type of change and, if it helps, the area in parentheses:

```
feat(sidebar): show the current branch first
fix(build): take the packaged version from the release tag
```

The usual types are `feat`, `fix`, `docs`, `test`, `refactor`, `build` and `ci`.

## Open a pull request

Push the branch to your fork, then open a pull request against `main`:

```bash
git push -u origin my-change
```

Say what the change does and why, and how you tested it, including on which operating system. Add a screenshot if it changes how Sprig looks. If it fixes an issue, write `Fixes #123` with the issue's number so that merging closes it.

A maintainer will review it and may ask for changes. Push more commits to the same branch to update the pull request.

## Track issues in Sprig

This repository is set up to show its GitHub issues in Sprig's **Tickets** view. Sprig uses the GitHub sign-in git already has. If git has none, open the gear in the **Tracker** section and choose **Sign in…**.

You can open issues and comment on them this way. Only people with access to this repository can change labels, which Sprig uses to mark an issue as in progress.

## License

Sprig uses the [MIT License](LICENSE). By contributing, you agree that your contribution is released under it.
