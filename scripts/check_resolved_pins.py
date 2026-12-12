#!/usr/bin/env python3
"""Allow SwiftPM to update originHash, but never silently change dependency pins."""
import json
from pathlib import Path
import subprocess
import sys


def pins(document):
    return {pin["identity"]: pin for pin in document["pins"]}


for filename in sys.argv[1:]:
    committed = json.loads(subprocess.check_output(["git", "show", f"HEAD:{filename}"]))
    resolved = json.loads(Path(filename).read_text())
    if pins(committed) != pins(resolved):
        raise SystemExit(f"Dependency pins changed during native resolution: {filename}")
    crypto = pins(resolved)["swift-crypto"]
    if crypto["location"] != "https://github.com/apple/swift-crypto.git" or crypto["state"]["version"] != "4.5.2":
        raise SystemExit("Expected the verified Apple Swift Crypto 4.5.2 dependency")
    print(f"Verified {len(pins(resolved))} unchanged dependency pins: {filename}")
