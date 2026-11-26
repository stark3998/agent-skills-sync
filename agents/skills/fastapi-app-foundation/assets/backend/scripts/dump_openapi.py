"""Write the OpenAPI contract to backend/openapi.json (source for the generated TypeScript and Swift clients).

Usage:  python scripts/dump_openapi.py [--check]
  --check  exit 1 if the committed file differs (CI guard against unreviewed API changes).
"""

import json
import os
import sys
from pathlib import Path

os.environ.setdefault("ENV", "test")
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.config import Settings  # noqa: E402
from app.main import create_app  # noqa: E402

OUT = Path(__file__).resolve().parents[1] / "openapi.json"


def main() -> int:
    app = create_app(settings=Settings(_env_file=None, env="test", static_dir="__none__"))
    spec = json.dumps(app.openapi(), indent=2, sort_keys=True) + "\n"
    if "--check" in sys.argv:
        current = OUT.read_text(encoding="utf-8") if OUT.exists() else ""
        if current != spec:
            print("openapi.json is out of date: run `python scripts/dump_openapi.py` and commit it.")
            return 1
        print("openapi.json is up to date")
        return 0
    OUT.write_text(spec, encoding="utf-8")
    print(f"wrote {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
