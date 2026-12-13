"""Write the synthetic feed to a binary file for the C baseline."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "model"))
from market import generate  # noqa: E402

n = int(sys.argv[1]) if len(sys.argv) > 1 else 200_000
out = sys.argv[2] if len(sys.argv) > 2 else "feed.bin"
Path(out).write_bytes(b"".join(m.raw for m in generate(n, seed=7)))
print(f"wrote {n} messages to {out}")
