"""The models the app offers, as in the Mac app (app/Sources/ColleoCore/BrainLaunch.swift)."""

import json
import os
import shutil
from pathlib import Path

# (name, vendor, the variable its key goes in, default model, where to get a key)
PROVIDERS = [
    ("OpenRouter", "openrouter", "OPENROUTER_API_KEY", "anthropic/claude-haiku-5.5", "openrouter.ai/keys"),
    ("OpenAI", "openai", "OPENAI_API_KEY", "gpt-6-luna", "platform.openai.com/api-keys"),
    ("Anthropic", "anthropic", "ANTHROPIC_API_KEY", "claude-haiku-5-5", "console.anthropic.com/settings/keys"),
    ("Gemini", "gemini", "GEMINI_API_KEY", "gemini-3.1-flash-lite", "aistudio.google.com/apikey"),
    ("DeepSeek", "deepseek", "DEEPSEEK_API_KEY", "deepseek-flash", "platform.deepseek.com/api_keys"),
    ("Groq", "groq", "GROQ_API_KEY", "", "console.groq.com/keys"),
    ("Mistral", "mistral", "MISTRAL_API_KEY", "", "console.mistral.ai/api-keys"),
    ("xAI", "xai", "XAI_API_KEY", "", "console.x.ai"),
    ("Qwen", "qwen", "DASHSCOPE_API_KEY", "", "modelstudio.console.alibabacloud.com"),
    ("Moonshot", "moonshot", "MOONSHOT_API_KEY", "", "platform.moonshot.ai/console/api-keys"),
    ("Z.ai", "zai", "ZAI_API_KEY", "", "z.ai/manage-apikey/apikey-list"),
    ("Together", "together", "TOGETHER_API_KEY", "", "api.together.ai/settings/api-keys"),
    ("Fireworks", "fireworks", "FIREWORKS_API_KEY", "", "app.fireworks.ai/settings/users/api-keys"),
    ("Cerebras", "cerebras", "CEREBRAS_API_KEY", "", "cloud.cerebras.ai"),
    ("Vercel", "vercel", "AI_GATEWAY_API_KEY", "", "vercel.com/ai-gateway"),
    ("Local", "ollama", "", "qwen3-vl:4b-instruct", ""),
    ("ChatGPT plan", "chatgpt", "", "default", ""),
    ("Demo", "fake", "", "demo", ""),
]
KEYS = [p[2] for p in PROVIDERS if p[2]]
SPEECH = [
    ("parakeet:v3", "Parakeet v3", "25 European languages, English included"),
    ("whisper:turbo", "Whisper turbo", "Nearly every language, with Chinese and Japanese"),
    ("whisper:small", "Whisper small", "Nearly every language, for a slower computer"),
    ("canary:180m-flash", "Canary flash", "English, German, French and Spanish"),
]
SPOKEN = [
    ("", "Detect automatically"), ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
    ("pt", "Portuguese (Brazil)"), ("ar", "Arabic"), ("hi", "Hindi"), ("zh", "Chinese"), ("ja", "Japanese"),
    ("ko", "Korean"), ("ru", "Russian"),
]  # fmt: skip


def provider(name):
    return next((p for p in PROVIDERS if p[0] == name), PROVIDERS[0])


def spec(name, model):
    _, vendor, _, default, _ = provider(name)
    return f"{vendor}:{model.strip() or default}"


def scripted(name):
    """A script knows nothing about the real screen, so it may never act."""
    return provider(name)[1] == "fake"


def codex_signed_in(home=None):
    """A ChatGPT plan signed in through the Codex CLI, by the file it leaves; its content is not kept."""
    home = home or Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
    try:
        saved = json.loads((home / "auth.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    return isinstance(saved, dict) and bool(saved.get("tokens"))


def codex():
    return "missing" if not shutil.which("codex") else "signedIn" if codex_signed_in() else "signedOut"


def first_working(saved_keys, chatgpt):
    """What works with what is on this computer already: a saved key, then a plan, else the first of the list."""
    for name, _, key, default, _ in PROVIDERS:
        if key in saved_keys and default:
            return name, default
    return ("ChatGPT plan", "default") if chatgpt == "signedIn" else (PROVIDERS[0][0], PROVIDERS[0][3])


def chores(order, name, model, saved_keys, chatgpt):
    """Who can take a chore: (chosen in order, the others). The main model always stays."""

    def entry(ident, p, m):
        paid = bool(p[2])
        detail = "API key, costs money" if paid else "On this Mac" if p[1] == "ollama" else "Included in your plan"
        return {"id": ident, "title": p[0], "detail": detail, "spec": spec(p[0], m), "paid": paid}

    have = [entry("main", provider(name), model)]
    for p in PROVIDERS:
        ready = chatgpt == "signedIn" if p[1] == "chatgpt" else p[2] in saved_keys
        if p[0] != name and p[3] and p[1] not in ("ollama", "fake") and ready:
            have.append(entry(p[0], p, p[3]))
    ids = order if "main" in order else [*order, "main"]
    chosen = [next(e for e in have if e["id"] == i) for i in dict.fromkeys(ids) if any(e["id"] == i for e in have)]
    return chosen, [e for e in have if e not in chosen]
