"""Compile a SHA-pinned MobileSAM conversion on the Mac build host only."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
URL = "https://huggingface.co/mlboydaisuke/coreml-zoo/resolve/9a0505a69090570807bace7243a3275260b5a0eb/mobilesam/MobileSAM.zip"
SHA = "0d8d48cb90a48cd860cc3105f54fdeca2a3cb75876a7c936e7243221e3f24681"
WEIGHTS = "mobile_sam_prompt_encoder_weights.json"


def prepare():
    target = ROOT / "Resources" / "MobileSubject"
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        archive = tmp / "models.zip"
        subprocess.run(["curl", "--fail", "--location", "--retry", "3", "--max-time", "150",
                        URL, "-o", str(archive)], check=True)
        if hashlib.sha256(archive.read_bytes()).hexdigest() != SHA:
            raise ValueError("Unexpected MobileSAM archive checksum")
        output = tmp / "MobileSubject"
        output.mkdir()
        with ZipFile(archive) as package:
            for stage in ["encoder", "decoder"]:
                name = "mobile_sam_" + stage + ".mlpackage"
                for suffix in ["Manifest.json", "Data/com.apple.CoreML/model.mlmodel",
                               "Data/com.apple.CoreML/weights/weight.bin"]:
                    package.extract(name + "/" + suffix, tmp)
                subprocess.run(["xcrun", "coremlcompiler", "compile", str(tmp / name), str(output)], check=True)
            raw = package.read(WEIGHTS)
            if json.loads(raw)["embed_dim"] != 256:
                raise ValueError("Unexpected MobileSAM prompt encoder")
            (output / WEIGHTS).write_bytes(raw)
        target.parent.mkdir(exist_ok=True)
        if target.exists():
            raise FileExistsError("Remove the previously generated Resources/MobileSubject before rebuilding")
        shutil.move(str(output), str(target))


if __name__ == "__main__":
    prepare()
