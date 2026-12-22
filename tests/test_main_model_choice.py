"""The main model: an API key from any well-known service, or a ChatGPT plan."""

import pytest

from colleo.config import Config, ConfigError
from colleo.live import make_backend
from colleo.providers import get_provider

SERVICES = {
    "groq": ("GROQ_API_KEY", "https://api.groq.com/"),
    "mistral": ("MISTRAL_API_KEY", "https://api.mistral.ai/"),
    "xai": ("XAI_API_KEY", "https://api.x.ai/"),
    "qwen": ("DASHSCOPE_API_KEY", "https://dashscope-intl.aliyuncs.com/"),
    "moonshot": ("MOONSHOT_API_KEY", "https://api.moonshot.ai/"),
    "zai": ("ZAI_API_KEY", "https://api.z.ai/"),
    "together": ("TOGETHER_API_KEY", "https://api.together.xyz/"),
    "fireworks": ("FIREWORKS_API_KEY", "https://api.fireworks.ai/"),
    "cerebras": ("CEREBRAS_API_KEY", "https://api.cerebras.ai/"),
}


@pytest.mark.parametrize("spec", ["antigravity:auto", "agy:auto", "antigravity:"])
def test_an_antigravity_plan_is_not_a_main_model(spec):
    with pytest.raises(ConfigError, match="API key or your ChatGPT plan"):
        get_provider(spec, Config())


def test_nor_a_live_voice():
    with pytest.raises(ValueError, match="API key or your ChatGPT plan"):
        make_backend("antigravity-live:auto", Config())


@pytest.mark.parametrize("vendor", SERVICES)
def test_each_service_gets_its_own_key_at_its_own_address(vendor, monkeypatch):
    env, base = SERVICES[vendor]
    monkeypatch.setenv(env, "k-" + vendor)
    monkeypatch.setenv("OPENAI_COMPATIBLE_API_KEY", "someone-elses")
    p = get_provider(f"{vendor}:some/model", Config())
    assert p.name == f"{vendor}:some/model"
    assert p._key == "k-" + vendor and p.base_url.startswith(base)


def test_a_chatgpt_plan_stays():
    assert get_provider("chatgpt:default", Config()).name.startswith("chatgpt")
