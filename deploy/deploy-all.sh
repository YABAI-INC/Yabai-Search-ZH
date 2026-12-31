#!/usr/bin/env bash
# Fast deploy from this dev checkout to every serving copy.
#
# Usage: deploy/deploy-all.sh [--data] [--fast]
#   --data   also copy the databases to the main host and tablet: the MOE database and the
#            generated indexes. Refuses to run when an index is stale (regenerate_everything.py --check).
#   --fast   skip the test suite
#
# This is the direct path: it rsyncs the working tree, so it does not need a
# commit or push. Use deploy/release.sh when you want the git-based release.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

MAIN_SSH="${MAIN_SSH-nixos-nas}"
MAIN_DIR="${MAIN_DIR:-.links/yabaiSearchMain}"
TABLET_SSH="${TABLET_SSH:-u0_a249@127.0.0.1}"
TABLET_ADB="${TABLET_ADB:-192.168.188.105:5555}"
TABLET_PORT="${TABLET_PORT:-8022}"
TABLET_KEY="${TABLET_KEY:-/tmp/opencode/termux_key}"
TABLET_DIR="${TABLET_DIR:-yabai-search}"
if [ -f deploy/release.env ]; then
    # shellcheck disable=SC1091
    . deploy/release.env
fi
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
RUN_TESTS=1
for arg in "$@"; do
    case "$arg" in
        --data) SYNC_DATA=1 ;;
        --fast) RUN_TESTS=0 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

# The native opencc wheel needs libstdc++ outside `nix develop`. Check the
# import instead of trusting a non-empty LD_LIBRARY_PATH: a desktop session may
# set one that has nothing to do with libstdc++.
PYTHON=python3
[ -x .venv/bin/python ] && PYTHON=.venv/bin/python
if [ -d /nix/store ] && ! "$PYTHON" -c "import opencc" >/dev/null 2>&1; then
    for lib_dir in /nix/store/*-gcc-*-lib/lib; do
        [ -e "$lib_dir/libstdc++.so.6" ] || continue
        if LD_LIBRARY_PATH="$lib_dir:${LD_LIBRARY_PATH:-}"             "$PYTHON" -c "import opencc" >/dev/null 2>&1
        then
            export LD_LIBRARY_PATH="$lib_dir:${LD_LIBRARY_PATH:-}"
            break
        fi
    done
fi

if [ "$SYNC_DATA" = 1 ]; then
    # The derived indexes (definition_grams, gram_words, head_grams, ...) are built from the source
    # databases, and several of them are exact negative filters: a stale one hides results that exist.
    # Importers rebuild them when they finish; this makes sure nothing stale ships.
    echo "== indexes are current?"
    "$PYTHON" scripts/regenerate_everything.py --check || {
        echo "Stale indexes: run scripts/regenerate_everything.py, then deploy again." >&2
        exit 1
    }
fi

if [ "$RUN_TESTS" = 1 ] && [ -x .venv/bin/python ]; then
    echo "== tests"
    .venv/bin/python -m pytest -q
fi

# Keep each machine's local settings and generated/runtime state out of the
# copy. data/ is handled separately by --data.
COMMON_EXCLUDES=(
    --exclude=.git
    --exclude=.venv
    --exclude=.direnv
    --exclude=__pycache__
    --exclude='*.pyc'
    --exclude=.pytest_cache
    --exclude=.specify
    --exclude=.opencode
    --exclude=.stfolder
    --exclude=.stignore
    --exclude=.stversions
    --exclude=data
    --exclude=archives
    --exclude=run
    --exclude=deploy/env.local
    --exclude=deploy/release.env
    --exclude=deploy/worker/.wrangler
)

echo "== main ($(main_dest))"
rsync -a --delete "${COMMON_EXCLUDES[@]}" "$ROOT/" "$(main_dest)/"
if [ "$SYNC_DATA" = 1 ]; then
    sync_data_main
fi
main_sh "systemctl --user restart yabai-search-main.service"

echo "== tablet"
adb connect "$TABLET_ADB" >/dev/null 2>&1 || true
adb -s "$TABLET_ADB" forward "tcp:$TABLET_PORT" tcp:"$TABLET_PORT" >/dev/null 2>&1 || true
rsync -a --delete -e "ssh -p $TABLET_PORT -i $TABLET_KEY -o StrictHostKeyChecking=no" \
    "${COMMON_EXCLUDES[@]}" "$ROOT/" "$TABLET_SSH:$TABLET_DIR/"
if [ "$SYNC_DATA" = 1 ]; then
    TABLET_RSH="ssh -p $TABLET_PORT -i $TABLET_KEY -o StrictHostKeyChecking=no"
    $TABLET_RSH "$TABLET_SSH" "mkdir -p $TABLET_DIR/data/dictionary-databases/moe-taiwan $TABLET_DIR/data/dictionary-databases/baidu $TABLET_DIR/data/generated-indexes-optimizations"
    rsync -a -e "$TABLET_RSH" data/dictionary-databases/*.sqlite "$TABLET_SSH:$TABLET_DIR/data/dictionary-databases/"
    rsync -a -e "$TABLET_RSH" data/dictionary-databases/moe-taiwan/moe.sqlite "$TABLET_SSH:$TABLET_DIR/data/dictionary-databases/moe-taiwan/"
    rsync -a -e "$TABLET_RSH" data/dictionary-databases/baidu/baidu_clean.sqlite "$TABLET_SSH:$TABLET_DIR/data/dictionary-databases/baidu/"
    if [ -f data/ai-dictionaries/ja/ja_ai_v1.sqlite ]; then
        $TABLET_RSH "$TABLET_SSH" "mkdir -p $TABLET_DIR/data/ai-dictionaries/ja"
        rsync -a -e "$TABLET_RSH" data/ai-dictionaries/ja/ja_ai_v1.sqlite "$TABLET_SSH:$TABLET_DIR/data/ai-dictionaries/ja/"
    fi
    if [ -f data/ai-dictionaries/en/en_ai_v1.sqlite ]; then
        $TABLET_RSH "$TABLET_SSH" "mkdir -p $TABLET_DIR/data/ai-dictionaries/en"
        rsync -a -e "$TABLET_RSH" data/ai-dictionaries/en/en_ai_v1.sqlite "$TABLET_SSH:$TABLET_DIR/data/ai-dictionaries/en/"
    fi
    rsync -a -e "$TABLET_RSH" data/generated-indexes-optimizations/*.sqlite data/generated-indexes-optimizations/segmenter.pickle "$TABLET_SSH:$TABLET_DIR/data/generated-indexes-optimizations/"
fi
ssh -p "$TABLET_PORT" -i "$TABLET_KEY" -o StrictHostKeyChecking=no \
    "$TABLET_SSH" "pgrep -f '[g]unicorn yabai_site' | xargs -r kill"

wait_for() {
    local name="$1"
    shift
    for _ in $(seq 1 180); do
        if "$@" >/dev/null 2>&1; then
            echo "  $name ok"
            return 0
        fi
        sleep 1
    done
    echo "  $name did not answer within 180 s" >&2
    return 1
}

echo "== health"
wait_for main main_sh "curl -fsS --max-time 5 -o /dev/null http://127.0.0.1:8000/__ping"
wait_for tablet ssh -p "$TABLET_PORT" -i "$TABLET_KEY" \
    -o StrictHostKeyChecking=no "$TABLET_SSH" \
    "curl -fsS --max-time 5 -o /dev/null http://127.0.0.1:8000/__ping"


echo "== done"
