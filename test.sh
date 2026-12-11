#!/bin/bash
# Runs the vim engine, Markdown parser, config and notes library tests.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
swiftc -swift-version 5 -suppress-warnings Sources/VimEngine.swift Sources/MarkdownParser.swift Sources/Config.swift Sources/NoteLibrary.swift Tests/main.swift -o build/vimtests
./build/vimtests
