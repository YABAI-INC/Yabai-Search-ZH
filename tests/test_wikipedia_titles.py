"""The Wikipedia dump download (scripts/download-dictionaries/_wikipedia_titles.py)."""

from __future__ import annotations

import importlib.util
import io
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "download-dictionaries" / "_wikipedia_titles.py"
spec = importlib.util.spec_from_file_location("wikipedia_titles_under_test", SCRIPT)
titles = importlib.util.module_from_spec(spec)
spec.loader.exec_module(titles)


def test_the_download_names_itself(tmp_path, monkeypatch):
    """Wikimedia refuses Python's default User-Agent with a 403."""
    asked = []

    def urlopen(request, timeout=None):
        asked.append(request)
        return io.BytesIO(b"dump")

    monkeypatch.setattr(titles.urllib.request, "urlopen", urlopen)
    target = tmp_path / "new" / "page.sql.gz"
    titles._download("page.sql.gz", target)
    assert target.read_bytes() == b"dump"
    assert asked[0].full_url == titles.BASE + "page.sql.gz"
    assert asked[0].get_header("User-agent", "").startswith("yabai-search/")
