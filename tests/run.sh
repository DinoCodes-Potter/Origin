#!/bin/bash
# Runs Origin's real code against a real Ollama server and a real disk image. Needs macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v ollama >/dev/null || brew install ollama >/dev/null
ollama serve >/dev/null 2>&1 &
server=$!
trap 'kill $server' EXIT
for _ in $(seq 60); do curl -sf http://127.0.0.1:11434/v1/models >/dev/null && break; sleep 1; done
ollama pull all-minilm >/dev/null 2>&1
ollama pull qwen2.5:0.5b >/dev/null 2>&1

# A disk image of this build, and an "older" copy for it to replace.
rm -rf build/test && mkdir -p build/test/dmg build/test/installed
cp -R build/Origin.app build/test/dmg/
hdiutil create -quiet -volname Origin -srcfolder build/test/dmg -format UDZO build/test/new.dmg
cp -R build/Origin.app build/test/installed/
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 1.0" build/test/installed/Origin.app/Contents/Info.plist

SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find Origin -name '*.swift' ! -name OriginApp.swift | sort)
swiftc -o build/test/run "${SOURCES[@]}" tests/main.swift
build/test/run
