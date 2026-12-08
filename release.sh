#!/bin/bash
# Publishes a new version: tests, universal build, zip, Homebrew cask update, git push, GitHub release.
#   ./release.sh 1.0.1
set -euo pipefail
cd "$(dirname "$0")"

V="${1:?usage: ./release.sh <version>}"
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Commit your changes first." >&2
  exit 1
fi

echo "$V" > VERSION
./test.sh
./build.sh

ZIP="build/ScratchNote-$V.zip"
rm -f "$ZIP"
ditto -c -k --keepParent build/ScratchNote.app "$ZIP"
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)

sed -i '' -E "s/^  version \".*\"/  version \"$V\"/; s/^  sha256 \".*\"/  sha256 \"$SHA\"/" Casks/scratchnote.rb

git add VERSION Casks/scratchnote.rb
git commit -m "Release v$V"
git push
gh release create "v$V" "$ZIP" --title "ScratchNote $V" --generate-notes
echo "Released v$V"
