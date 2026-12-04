#!/usr/bin/env bash
set -euo pipefail

FORCE=0
if [[ "${1:-}" == "--force" || "${1:-}" == "-f" ]]; then
    FORCE=1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DICT_DIR="$HOME/Library/Application Support/SelectionPreview"
mkdir -p "$DICT_DIR"

EN_FILE="$DICT_DIR/dictionary-v1.sqlite"
ZH_FILE="$DICT_DIR/dictionary-zh-v1.sqlite"

ECDICT_REV="39cfb9672c0906b63569e0453c2e6abfb9ab182a"
ECDICT_URL="https://raw.githubusercontent.com/skywind3000/ECDICT/${ECDICT_REV}/ecdict.csv"
ECDICT_SHA256="d1ecbdf9ee2b920afb6f430ca6b6bb9f559588cf0dff86e04bd255f9390843cc"
CEDICT_URL="https://www.mdbg.net/chinese/export/cedict/cedict_1_0_ts_utf-8_mdbg.txt.gz"

NEED_EN=0
NEED_ZH=0
if [[ "$FORCE" -eq 1 || ! -f "$EN_FILE" ]]; then NEED_EN=1; fi
if [[ "$FORCE" -eq 1 || ! -f "$ZH_FILE" ]]; then NEED_ZH=1; fi

if [[ "$NEED_EN" -eq 0 && "$NEED_ZH" -eq 0 ]]; then
    echo "Both dictionaries are already installed (use --force to replace)."
    exit 0
fi

INSTALLER=""
if [[ -x "$SCRIPT_DIR/dist/CtrlLookup.app/Contents/MacOS/CtrlLookupDictionarySetup" ]]; then
    INSTALLER="$SCRIPT_DIR/dist/CtrlLookup.app/Contents/MacOS/CtrlLookupDictionarySetup"
elif [[ -x "$SCRIPT_DIR/macos/.build/release/CtrlLookupDictionarySetup" ]]; then
    INSTALLER="$SCRIPT_DIR/macos/.build/release/CtrlLookupDictionarySetup"
else
    echo "Building CtrlLookupDictionarySetup..."
    swift build --package-path "$SCRIPT_DIR/macos" -c release --product CtrlLookupDictionarySetup
    INSTALLER="$SCRIPT_DIR/macos/.build/release/CtrlLookupDictionarySetup"
fi

MODE="--install"
if [[ "$FORCE" -eq 1 ]]; then MODE="--replace"; fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

FAILED=()

if [[ "$NEED_EN" -eq 1 ]]; then
    echo "Downloading ECDICT (approximately 66 MB)..."
    EN_TMP="$TMP_DIR/ecdict.csv"
    if curl -fsSL "$ECDICT_URL" -o "$EN_TMP"; then
        ACTUAL_SHA="$(shasum -a 256 "$EN_TMP" | awk '{print $1}')"
        if [[ "$ACTUAL_SHA" != "$ECDICT_SHA256" ]]; then
            echo "Warning: ECDICT checksum mismatch. Installed dictionary was not changed." >&2
            FAILED+=("ECDICT")
        elif ! "$INSTALLER" english "$EN_TMP" "$MODE"; then
            FAILED+=("ECDICT")
        fi
    else
        echo "Warning: Failed to download ECDICT." >&2
        FAILED+=("ECDICT")
    fi
fi

if [[ "$NEED_ZH" -eq 1 ]]; then
    echo "Downloading CC-CEDICT (approximately 4 MB)..."
    ZH_TMP="$TMP_DIR/cedict.txt.gz"
    if curl -fsSL "$CEDICT_URL" -o "$ZH_TMP"; then
        if ! "$INSTALLER" chinese "$ZH_TMP" "$MODE"; then
            FAILED+=("CC-CEDICT")
        fi
    else
        echo "Warning: Failed to download CC-CEDICT." >&2
        FAILED+=("CC-CEDICT")
    fi
fi

if [[ ${#FAILED[@]} -gt 0 ]]; then
    echo "Could not install: ${FAILED[*]}" >&2
    exit 1
fi
echo "Dictionary setup complete."
