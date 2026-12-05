"""Fetch Apple's pinned Depth Anything V2 Small Core ML conversion for the iOS bundle."""
import hashlib
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
NAME = "DepthAnythingV2SmallF16"
REV = "cfef6f6f2a70783dedc0bfae40cecbc2052285d3"
BASE = f"https://huggingface.co/apple/coreml-depth-anything-v2-small/resolve/{REV}"
FILES = {
    "Manifest.json": "2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7",
    "Data/com.apple.CoreML/model.mlmodel": "44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042",
    "Data/com.apple.CoreML/weights/weight.bin": "fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed",
}

with tempfile.TemporaryDirectory() as directory:
    package = Path(directory) / f"{NAME}.mlpackage"
    for name, expected in FILES.items():
        file = package / name
        file.parent.mkdir(parents=True, exist_ok=True)
        url = f"{BASE}/{package.name}/{name}"
        subprocess.run(["curl", "--fail", "--location", "--retry", "3", "--max-time", "150", url, "-o", str(file)], check=True)
        if hashlib.sha256(file.read_bytes()).hexdigest() != expected:
            raise SystemExit(f"Core ML file checksum mismatch: {name}")
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(package), str(ROOT / "Resources")], check=True)
