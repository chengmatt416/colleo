"""Downloads of the optional parts go on after a broken connection."""

import hashlib
import http.server
import threading

import pytest

from colleo.browser import install

DATA = bytes(range(256)) * 4000


@pytest.fixture
def server(monkeypatch):
    monkeypatch.setattr(install, "PAUSE_S", 0.0)
    state = {"ranges": True, "piece": 300_000, "asked": [], "status": 0}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            want = self.headers.get("Range")
            state["asked"].append(want)
            if state["status"]:
                self.send_error(state["status"])
                return
            start = int(want[6:-1]) if want and state["ranges"] else 0
            self.send_response(206 if start else 200)
            if start:
                self.send_header("Content-Range", f"bytes {start}-{len(DATA) - 1}/{len(DATA)}")
            self.send_header("Content-Length", str(len(DATA) - start))
            self.end_headers()
            self.wfile.write(DATA[start : start + state["piece"]])  # then the connection breaks

        def log_message(self, *_):
            pass

    s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    state["url"] = f"http://127.0.0.1:{s.server_port}/file"
    yield state
    s.shutdown()
    s.server_close()


SHA = hashlib.sha256(DATA).hexdigest()


def fetch(state, to, sha=SHA):
    steps = []
    install._fetch(state["url"], sha, to, steps.append)
    return sum(steps)


def test_it_goes_on_where_it_stopped(server, tmp_path):
    assert fetch(server, tmp_path / "x") == len(DATA)
    assert (tmp_path / "x").read_bytes() == DATA
    assert server["asked"][0] is None and len(server["asked"]) <= 5
    assert all(x.startswith("bytes=") and x != "bytes=0-" for x in server["asked"][1:])


def test_a_server_that_only_sends_whole_files_is_not_asked_forever(server, tmp_path):
    server["ranges"] = False
    with pytest.raises(install.InstallError, match="stopped"):
        fetch(server, tmp_path / "x")
    assert len(server["asked"]) == 1 + install.TRIES


def test_what_is_not_there_is_not_asked_for_again(server, tmp_path):
    server["status"] = 404
    with pytest.raises(install.InstallError, match="stopped"):
        fetch(server, tmp_path / "x")
    assert len(server["asked"]) == 1


def test_changed_contents_are_refused(server, tmp_path):
    with pytest.raises(install.InstallError, match="damaged"):
        fetch(server, tmp_path / "x", "0" * 64)
