#!/usr/bin/env bash
# Publish your committed changes to both serving machines.
# Run this inside the dev clone (the one you edit).
#
# Usage: deploy/release.sh [--data]
#   --data   also copy the databases to both machines (they are not in git): the MOE
#            database and the generated indexes. Refuses to run when an index is stale (see below).
#
# Steps: tests -> git push -> main update -> tablet update.
# The machines are updated one at a time and the run stops at the first
# failure, so the other one keeps serving (the Worker fails over to it).
# It does not commit for you; commit first.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Where the other copies live. Override in deploy/release.env.
MAIN_SSH="nixos-nas"
MAIN_DIR=".links/yabaiSearchMain"  # the link follows the folder wherever it moves
TABLET_SSH="u0_a249@127.0.0.1"
TABLET_ADB="192.168.188.105:5555"
TABLET_PORT=8022
TABLET_KEY="$HOME/.ssh/termux_key"
TABLET_DIR="yabai-search"
[ -f deploy/release.env ] && . deploy/release.env
# The main serving copy lives on another machine (the NAS): MAIN_SSH is its SSH name ("" = this
# machine) and MAIN_DIR the clone, relative to that machine's home. Override in deploy/release.env.
main_sh() { if [ -n "$MAIN_SSH" ]; then ssh "$MAIN_SSH" "$*"; else (cd ~ && bash -c "$*"); fi; }
main_dest() { if [ -n "$MAIN_SSH" ]; then echo "$MAIN_SSH:$MAIN_DIR"; else echo "$HOME/$MAIN_DIR"; fi; }
# The databases and generated files (not in git). rsync writes each file under a temp name and renames
# it, so a running app never sees a half-written database; --mkpath creates the folders.
sync_data_main() {
    local d; d="$(main_dest)"
    rsync -a --mkpath data/dictionary-databases/*.sqlite "$d/data/dictionary-databases/"
    rsync -a --mkpath data/dictionary-databases/moe-taiwan/moe.sqlite "$d/data/dictionary-databases/moe-taiwan/"
    rsync -a --mkpath data/dictionary-databases/baidu/baidu_clean.sqlite "$d/data/dictionary-databases/baidu/"
    if [ -f data/ai-dictionaries/ja/ja_ai_v1.sqlite ]; then
        rsync -a --mkpath data/ai-dictionaries/ja/ja_ai_v1.sqlite "$d/data/ai-dictionaries/ja/"
    fi
    if [ -f data/ai-dictionaries/en/en_ai_v1.sqlite ]; then
        rsync -a --mkpath data/ai-dictionaries/en/en_ai_v1.sqlite "$d/data/ai-dictionaries/en/"
    fi
    # The segmenter's word list; its cache (segmenter.pickle, below) only loads beside the same list.
    rsync -a --mkpath data/dl-base-dictionaries/cedict_userdict.txt data/dl-base-dictionaries/cedict_userdict.version "$d/data/dl-base-dictionaries/"
    rsync -a --mkpath data/generated-indexes-optimizations/*.sqlite data/generated-indexes-optimizations/segmenter.pickle "$d/data/generated-indexes-optimizations/"
}

SYNC_DATA=0
[ "${1:-}" = "--data" ] && SYNC_DATA=1

if [ -n "$(git status --porcelain)" ]; then
    echo "Uncommitted changes. Commit them first." >&2
    exit 1
fi

if [ "$SYNC_DATA" = 1 ]; then
    # The derived indexes (definition_grams, gram_words, head_grams, ...) are built from the source
    # databases, and several of them are exact negative filters: a stale one hides results that exist.
    # Importers rebuild them when they finish; this makes sure nothing stale ships.
    echo "== indexes are current?"
    if [ -x .venv/bin/python ]; then PYCHECK=.venv/bin/python; else PYCHECK="uv run python"; fi
    $PYCHECK scripts/regenerate_everything.py --check || {
        echo "Stale indexes: run scripts/regenerate_everything.py, then release again." >&2
        exit 1
    }
fi

echo "== tests"
if [ -x .venv/bin/python ]; then
    .venv/bin/python -m pytest -q
else
    uv run pytest -q
fi

echo "== push"
git push

SSH=(ssh -p "$TABLET_PORT" -i "$TABLET_KEY" "$TABLET_SSH")

echo "== main ($(main_dest))"
if [ "$SYNC_DATA" = 1 ]; then
    sync_data_main
fi
# A copy of the clone's own update.sh runs, so the pull cannot rewrite the script while bash reads it.
main_sh "cd $MAIN_DIR && t=\$(mktemp) && cp deploy/update.sh \$t && bash \$t main \$PWD; c=\$?; rm -f \$t; exit \$c"

echo "== tablet"
# The tablet only accepts ADB inbound, so reach SSH through an ADB forward.
if command -v adb >/dev/null 2>&1; then
    adb -s "$TABLET_ADB" forward "tcp:$TABLET_PORT" tcp:"$TABLET_PORT" >/dev/null 2>&1 || true
fi
if [ "$SYNC_DATA" = 1 ]; then
    "${SSH[@]}" "mkdir -p $TABLET_DIR/data/dictionary-databases/moe-taiwan $TABLET_DIR/data/dictionary-databases/baidu $TABLET_DIR/data/generated-indexes-optimizations"
    rsync -a -e "ssh -p $TABLET_PORT -i $TABLET_KEY" \
        data/dictionary-databases/*.sqlite "$TABLET_SSH:$TABLET_DIR/data/dictionary-databases/"
    rsync -a -e "ssh -p $TABLET_PORT -i $TABLET_KEY" \
        data/dictionary-databases/moe-taiwan/moe.sqlite "$TABLET_SSH:$TABLET_DIR/data/dictionary-databases/moe-taiwan/"
    rsync -a -e "ssh -p $TABLET_PORT -i $TABLET_KEY" \
        data/dictionary-databases/baidu/baidu_clean.sqlite "$TABLET_SSH:$TABLET_DIR/data/dictionary-databases/baidu/"
    if [ -f data/ai-dictionaries/ja/ja_ai_v1.sqlite ]; then
        "${SSH[@]}" "mkdir -p $TABLET_DIR/data/ai-dictionaries/ja"
        rsync -a -e "ssh -p $TABLET_PORT -i $TABLET_KEY" \
            data/ai-dictionaries/ja/ja_ai_v1.sqlite "$TABLET_SSH:$TABLET_DIR/data/ai-dictionaries/ja/"
    fi
    if [ -f data/ai-dictionaries/en/en_ai_v1.sqlite ]; then
        "${SSH[@]}" "mkdir -p $TABLET_DIR/data/ai-dictionaries/en"
        rsync -a -e "ssh -p $TABLET_PORT -i $TABLET_KEY" \
            data/ai-dictionaries/en/en_ai_v1.sqlite "$TABLET_SSH:$TABLET_DIR/data/ai-dictionaries/en/"
    fi
    rsync -a -e "ssh -p $TABLET_PORT -i $TABLET_KEY" \
        data/generated-indexes-optimizations/*.sqlite data/generated-indexes-optimizations/segmenter.pickle "$TABLET_SSH:$TABLET_DIR/data/generated-indexes-optimizations/"
fi
"${SSH[@]}" "cd $TABLET_DIR && deploy/update.sh tablet"

echo "== done"
"$ROOT/deploy/check.sh"
