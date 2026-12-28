"""Too many searches at once are refused, and everything else still answers (yabai_site/middleware.py)."""

from __future__ import annotations

import threading

import pytest
from django.http import HttpResponse
from django.test import RequestFactory

from yabai_site import middleware


@pytest.fixture
def busy(monkeypatch):
    """The middleware with a limit of 2, and two searches that run until released."""
    monkeypatch.setattr(middleware, "_ADMISSION_LIMIT", 2)
    release = threading.Event()
    running = threading.Semaphore(0)

    def view(request):
        if request.GET.get("slow"):
            running.release()
            release.wait(10)
        if request.GET.get("fail"):
            raise RuntimeError("broken search")
        return HttpResponse("ok")

    stamp = middleware.RequestStampMiddleware(view)
    get = RequestFactory().get
    threads = [threading.Thread(target=stamp, args=(get("/api/search?slow=1"),)) for _ in range(2)]
    for thread in threads:
        thread.start()
    for _ in threads:
        assert running.acquire(timeout=5)

    def finish():
        release.set()
        for thread in threads:
            thread.join(5)

    yield (lambda url: stamp(get(url))), finish
    finish()


def test_searches_over_the_limit_are_told_to_come_back(busy):
    send, finish = busy
    refused = send("/api/search?q=a")
    assert refused.status_code == 503 and refused["Retry-After"] == "1"
    assert send("/about").status_code == 200  # only searches are limited
    finish()
    assert send("/api/search?q=a").status_code == 200


def test_a_failed_search_gives_its_place_back(busy):
    send, finish = busy
    finish()
    for _ in range(3):
        with pytest.raises(RuntimeError):
            send("/api/search?fail=1")
    assert send("/api/search?q=a").status_code == 200
    assert middleware._searches == 0


@pytest.mark.parametrize(
    ("admission", "threads", "limit"),
    [(None, None, 6), (None, "4", 2), (None, "1", 1), ("0", "8", 0), ("3", "8", 3), ("", "", 6)],
)
def test_the_limit_leaves_threads_free(monkeypatch, admission, threads, limit):
    for name, value in (("YABAI_ADMISSION", admission), ("YABAI_THREADS", threads)):
        if value is None:
            monkeypatch.delenv(name, raising=False)
        else:
            monkeypatch.setenv(name, value)
    assert middleware._admission_limit() == limit
