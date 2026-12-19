"""Text-only OpenRouter client using Local Dive's provider and OpenCode auth."""
import json
import sys
from pathlib import Path

import httpx
from localdive.providers.openai_compat import OpenAICompatBrain, ProviderError

BASE = "https://openrouter.ai/api/v1"
MODELS = ("nvidia/nemotron-3.5-super-vl:free", "google/gemma-4-31b-it:free",
          "google/gemma-4-26b-a4b-it:free")


def eligible(model):
    prices = model.get("pricing") or {}
    return (model.get("id") in MODELS
            and "tools" in (model.get("supported_parameters") or [])
            and "image" in model.get("architecture", {}).get("input_modalities", [])
            and {"prompt", "completion"} <= prices.keys()
            and all(float(value) == 0 for value in prices.values()))


def select_model(preferred, available):
    order = [preferred] if preferred in MODELS else []
    order += [name for name in MODELS if name != preferred]
    return next((name for name in order if name in available), None)


def ask(prompt):
    auth = Path.home() / ".local/share/opencode/auth.json"
    key = json.loads(auth.read_text())["openrouter"]["key"]
    if not key:
        raise SystemExit("Connect OpenRouter in OpenCode first.")
    catalog = httpx.get(BASE + "/models", timeout=20)
    catalog.raise_for_status()
    available = {m["id"] for m in catalog.json()["data"] if eligible(m)}
    model = select_model(None, available)
    if not model:
        raise SystemExit("No approved free model available. No prompt sent.")
    print(f"OpenRouter · {model}", file=sys.stderr)
    with OpenAICompatBrain(BASE, model, api_key=key, vision=False) as client:
        result = client.step([{"role": "user", "content": prompt}], [])
    if not result.content:
        raise SystemExit("No text returned by OpenRouter.")
    return result.content


if __name__ == "__main__":
    try:
        prompt = " ".join(sys.argv[1:]) or input("Ask Nephlim > ")
        if prompt.strip():
            print(ask(prompt))
    except (OSError, ValueError, KeyError, TypeError):
        sys.exit("Check the OpenCode OpenRouter credential and model catalog.")
    except (httpx.HTTPError, ProviderError) as error:
        response = getattr(error.__cause__, "response", None)
        status = response.status_code if response is not None else "unavailable"
        sys.exit(f"OpenRouter request failed ({status}). Check connectivity, key and free quota.")
