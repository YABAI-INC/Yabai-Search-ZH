#!/usr/bin/env python3
"""Build data/ai-dictionaries/en/en_ai_v1.sqlite, the site's "English V1 (AI-generated)" dictionary, from en_v1.csv.

The CSV has the format of ja_v1.csv (one sense per line, fields separated by "; ": headword `简 [繁]`, alternate forms,
reading, other readings, English definition, synonyms). Same tables and same builder as import_ja_ai.py; only the
text of a sense differs.

Usage (from the project root):
    uv run python scripts/download-dictionaries/import_en_ai.py
    uv run python scripts/download-dictionaries/import_en_ai.py /path/to/en_v1.csv
"""

from __future__ import annotations

import argparse
import re
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import _indexes  # noqa: E402  (rebuilds the derived indexes when the import is done; --no-indexes skips it)
from import_ja_ai import ROOT, build, db  # noqa: E402

DEFAULT_INPUT = ROOT / "data" / "ai-dictionaries" / "en" / "en_v1.csv"


def english_text(definition: str, synonyms: str) -> str:
    """The definition, then the synonyms it does not already say: "the organ of hearing; ear"."""
    extra = [x.strip() for x in synonyms.split(",")
             if x.strip() and not re.search(rf"(?<!\w){re.escape(x.strip())}(?!\w)", definition, re.IGNORECASE)]
    return "; ".join(part for part in (definition, ", ".join(extra)) if part)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("csv", nargs="?", type=Path, default=DEFAULT_INPUT, help="the en_v1.csv to import")
    parser.add_argument("--db", type=Path, default=db.EN_AI_DB_PATH)
    args = parser.parse_args()
    args.db.parent.mkdir(parents=True, exist_ok=True)
    # Built beside the live file, then renamed over it: a running server keeps reading the old one meanwhile.
    with tempfile.TemporaryDirectory(dir=args.db.parent) as directory:
        temporary = Path(directory) / args.db.name
        build(args.csv, temporary, "en_ai", english_text)
        temporary.replace(args.db)


if __name__ == "__main__":
    sys.exit(_indexes.run(main))
