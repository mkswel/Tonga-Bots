"""Run the actual Firestorm round controller on a deterministic offline server."""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as temp:
    test = Path(temp) / "firestorm.luau"
    module = (root / "Server/FirestormRound.lua").read_text(encoding="utf-8-sig")
    firestorm = (root / "Server/Firestorm.lua").read_text(encoding="utf-8-sig")
    field = (root / "Server/FirestormField.lua").read_text(encoding="utf-8-sig")
    doors = (root / "Server/Movement/Doors.lua").read_text(encoding="utf-8-sig")
    steering = (root / "Server/Movement/Steering.lua").read_text(encoding="utf-8-sig")
    suite = (root / "Tests/firestorm.luau").read_text(encoding="utf-8-sig")
    resources = (root / "Server/FirestormResources.lua").read_text(encoding="utf-8-sig")
    test.write_text(
        "local resources = [====[" + resources + "]====]\n"
        + "local source = [====[" + module + "]====]\n"
        + "local firestormSource = [====[" + firestorm + "]====]\n"
        + "local fieldSource = [====[" + field + "]====]\n"
        + "local doorsSource = [====[" + doors + "]====]\n"
        + "local steeringSource = [====[" + steering + "]====]\n"
        + suite,
        encoding="utf-8",
    )
    sys.exit(subprocess.call([sys.argv[1] if len(sys.argv) > 1 else "luau", str(test)]))
