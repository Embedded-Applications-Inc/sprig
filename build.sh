#!/usr/bin/env bash
# Builds a release of Sprig for Linux x64: dist/sprig-<version>-linux-x64.tar.gz
# and deploys the app to _deploy/sprig (close Sprig there first).
# Runs scripts/package_linux.sh; see the Releases section of README.md for what it needs.
# On Windows, run build.cmd instead.
exec bash "$(dirname "$0")/scripts/package_linux.sh" --deploy-to _deploy/sprig "$@"
