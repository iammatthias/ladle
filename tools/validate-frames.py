# /// script
# dependencies = ["jsonschema"]
# ///
"""validate-frames.py SCHEMA FRAMES: checks every line of FRAMES, a frame a client sent, against
SCHEMA's ClientFrame. Prints the frames that fail, grouped by method, and exits 1 if any does."""
import collections, json, sys
from jsonschema import Draft202012Validator

schema = json.load(open(sys.argv[1]))
schema.pop("anyOf")
validator = Draft202012Validator({**schema, "$ref": "#/$defs/ClientFrame"})
failures, counts = collections.defaultdict(list), collections.Counter()
for line in open(sys.argv[2]):
    frame = json.loads(line)
    method = frame.get("method", "?")
    counts[method] += 1
    reasons = sorted({error.message for error in validator.iter_errors(frame)})
    if reasons:
        failures[method].append((line.strip(), "; ".join(reasons[:3])))
print(f"{sum(counts.values())} frames: " + ", ".join(f"{m} {n}" for m, n in sorted(counts.items())))
for method, items in sorted(failures.items()):
    print(f"\n{method}: {len(items)} of {counts[method]} fail")
    for frame, reason in items[:5]:
        print(f"  {frame[:300]}\n    {reason[:400]}")
sys.exit(1 if failures else 0)
