"""Run the Python reference codec for the Elm integration check."""
import json
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / "tests"))
from test_phrase import decode, phrase  # noqa: E402

model = json.loads((root / "models/phrase-v9.json").read_text(encoding="utf-8"))
request = json.load(sys.stdin)
if request["operation"] == "encode":
    result = [phrase.encode(model, int(value, 16)) for value in request["values"]]
else:
    result = [decode(model, text) for text in request["values"]]
    result = [f"{value:016x}" if value is not None else None for value in result]
json.dump(result, sys.stdout)
