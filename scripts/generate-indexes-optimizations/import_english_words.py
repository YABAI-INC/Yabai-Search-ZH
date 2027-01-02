#!/usr/bin/env python3
"""Build english_words.sqlite: the English words that are searched before their pinyin reading.

One row per word (or phrase) that is a complete CC-CEDICT definition once notes in parentheses and a leading
"to/a/an/the" are removed: "side", "long", "die" (from "to die"). A word that only appears inside longer
definitions is left out, and so is one that only spells its own headword's pinyin (妈 "ma"), or that is the
pinyin name of something, two syllables or more (四川省 "Sichuan Province"): the pinyin search finds those better. Only CC-CEDICT, because Wiktionary defines thousands of places by their
pinyin ("Chengdu"). Read by db.english_first().

Usage (from the project root):
    uv run python scripts/generate-indexes-optimizations/import_english_words.py
"""

from __future__ import annotations

import re
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from yabai_search import db, relevance  # noqa: E402
from yabai_search.pinyin import to_toneless  # noqa: E402

# Derived indexes live in db.GENERATED_DIR, not in data/ itself.
DB_PATH = ROOT / "data" / "generated-indexes-optimizations" / "english_words.sqlite"


def whole_words(rows) -> set[str]:
    """The English words of (pinyin, english) rows, see the module docstring."""
    found: set[str] = set()
    pinyin_names: set[str] = set()
    for pinyin, english in rows:
        reading = to_toneless(pinyin or "")
        syllables = [to_toneless(syllable) for syllable in (pinyin or "").split()]
        starts = {"".join(syllables[:size]) for size in range(2, len(syllables) + 1)}
        pinyin_names |= starts.intersection(re.findall("[a-zü]+", (english or "").lower()))
        for _sense, gloss in relevance.split_alternatives(english):
            if relevance.is_reference_gloss(gloss):
                continue
            word = relevance.normalize_gloss(gloss)
            if re.search("[a-z]", word) and re.sub("[^a-zü]", "", word) != reading:
                found.add(word)
    return found - pinyin_names


def build() -> None:
    DB_PATH.parent.mkdir(parents=True, exist_ok=True)
    source = sqlite3.connect(f"file:{db.DB_PATH}?mode=ro", uri=True)
    try:
        words = whole_words(source.execute("SELECT pinyin, english FROM entries"))
    finally:
        source.close()
    DB_PATH.unlink(missing_ok=True)
    connection = sqlite3.connect(DB_PATH)
    connection.execute("CREATE TABLE whole_words (word TEXT PRIMARY KEY) WITHOUT ROWID")
    connection.executemany("INSERT INTO whole_words VALUES (?)", ((word,) for word in sorted(words)))
    connection.commit()
    connection.close()
    print(f"done: {len(words)} words -> {DB_PATH} ({DB_PATH.stat().st_size / 1e6:.1f} MB)")


if __name__ == "__main__":
    build()
