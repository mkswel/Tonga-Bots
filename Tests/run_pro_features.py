"""Compile the plugin and run focused Pro-port regressions against the real modules."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MODULES = (
    "Shared/Config", "Server/Behavior", "Server/Combat/Aiming",
    "Shared/CuratedRoutes", "Server/Movement/RoutePoints", "Server/Objectives/RepairVehicles",
    "Server/RepairCall",
)


def main():
    luau = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("luau")
    compiler = luau.with_name("luau-compile.exe" if luau.suffix == ".exe" else "luau-compile")
    files = sorted(p for directory in ("Server", "Client", "Shared")
                   for p in (ROOT / directory).rglob("*.lua"))
    for source in files:
        result = subprocess.run([str(compiler), "--binary", str(source)], stdout=subprocess.DEVNULL)
        if result.returncode:
            return result.returncode
    print(f"PASS Luau compilation of {len(files)} plugin modules", flush=True)
    with tempfile.TemporaryDirectory(prefix="tonga-bots-pro-") as temporary:
        suite = Path(temporary) / "pro_features.luau"
        with suite.open("w", encoding="utf-8") as output:
            output.write("local sources = {}\n")
            for module in MODULES:
                source = (ROOT / (module + ".lua")).read_text(encoding="utf-8-sig")
                output.write(f'sources["{Path(module).name}"] = [====[{source}]====]\n')
            output.write((ROOT / "Tests/pro_features.luau").read_text(encoding="utf-8"))
        return subprocess.call([str(luau), str(suite)])


if __name__ == "__main__":
    sys.exit(main())
