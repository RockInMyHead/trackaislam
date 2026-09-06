import json
import os
import sys

runtime = os.environ.get(
    "TRACKAI_RUNTIME_DIR",
    r"C:\Users\cursoruser\projects\trackaislam\windows-runtime\dist",
)
os.environ["TRACKAI_RUNTIME_DIR"] = runtime
os.environ.setdefault("TRACKAI_LOCAL_DATA_DIR", r"C:\Users\cursoruser\trackai-data")
sys.path.insert(0, runtime)
os.chdir(runtime)

import worker  # noqa: E402

print(json.dumps(worker.health(), indent=2))
