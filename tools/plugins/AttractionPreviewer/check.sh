#!/usr/bin/env bash
# Syntax gate for the previewer modules.
#
# luau-lsp's type checker is useless to us here without a Roblox definitions file — every
# `game`, `Instance`, `Vector3` reads as an unknown global and drowns the output. Parse errors
# are what actually break a plugin at load, so we run with --platform=standard (which silences
# the definitions warning) and report only SyntaxError lines.
set -uo pipefail
cd "$(dirname "$0")"

LSP=$(ls ~/.aftman/tool-storage/JohnnyMorganz/luau-lsp/*/luau-lsp.exe 2>/dev/null | head -1)
if [ -z "$LSP" ]; then echo "luau-lsp not found under ~/.aftman/tool-storage" >&2; exit 2; fi

FILES=$(find src -name '*.luau' | sort)
OUT=$("$LSP" analyze --platform=standard $FILES 2>&1)
ERRS=$(echo "$OUT" | grep -i "SyntaxError" || true)

if [ -n "$ERRS" ]; then
	echo "$ERRS"
	echo "=== FAIL: $(echo "$ERRS" | wc -l) syntax error(s) ==="
	exit 1
fi
echo "=== OK: no syntax errors ($(echo "$FILES" | wc -l) files) ==="
