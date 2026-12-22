"""The AI included with a Colleo plan: its key is this Mac's sign-in, never an environment variable."""

import json

import pytest

from colleo.config import Config
from colleo.providers import ConfigError, get_provider
from colleo.phone.hosted import Account


def test_the_key_is_the_sign_in(tmp_path, monkeypatch):
    monkeypatch.setenv("OPENAI_API_KEY", "someone-elses")
    cfg = Config(data_dir=str(tmp_path))
    assert cfg.api_key("colleo") is None
    account = Account(tmp_path)
    account.path.write_text(json.dumps({"token": "this-mac"}))
    assert cfg.api_key("colleo") == "this-mac"
    assert cfg.base_urls["colleo"] == "https://colleo.ideastone.tech/ai/v1"


def test_without_a_sign_in_nothing_is_sent(tmp_path, monkeypatch):
    monkeypatch.setenv("OPENAI_API_KEY", "someone-elses")
    try:
        provider = get_provider("colleo:z-ai/glm-5.3-flash", Config(data_dir=str(tmp_path)))
    except ConfigError:
        return
    assert "someone-elses" not in repr(vars(provider))


@pytest.mark.parametrize(
    "state, shown",
    [
        ({"token": "t", "ai": True, "purse": {"left": 64, "next": 2000}}, {"left": 64, "next": 2.0}),
        ({"token": "t", "ai": True, "purse": {"left": 0, "next": None}}, {"left": 0, "next": 0}),
        ({"token": "t", "ai": False, "purse": None}, None),
        ({}, None),
    ],
)
def test_the_number_the_app_shows(tmp_path, state, shown):
    from types import SimpleNamespace

    from colleo.phone.link import Phone

    (tmp_path / "account.json").write_text(json.dumps(state))
    assert Phone(SimpleNamespace(dir=tmp_path)).ai == shown


def test_signed_out_says_where_to_sign_in():
    from colleo.server.dispatch import MissingKey

    said = str(MissingKey("colleo", "COLLEO_API_KEY"))
    assert "Sign in" in said and "Paste" not in said
