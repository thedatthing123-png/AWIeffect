"""Build the four-file offline overlay reader for one iOS SDK. No pack media is bundled."""
import argparse
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BRIDGE = ROOT / "scripts" / "overlay_codec"
VERSION = "9.1"
SHA = "1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"
LIBS = ["libavformat", "libavcodec", "libswscale", "libavutil"]


def run(*args, cwd=None):
    subprocess.run([str(a) for a in args], cwd=cwd, check=True)


def prepare(sdk, arch):
    out = ROOT / "build" / "overlay-codec" / sdk
    lib = out / "libAWIOverlay.a"
    if lib.is_file() and (out / "COPYING.LGPLv2.1").is_file() and (out / arch).is_file():
        return
    out.mkdir(parents=True, exist_ok=True)
    sysroot = subprocess.check_output(["xcrun", "--sdk", sdk, "--show-sdk-path"], text=True).strip()
    target = arch + "-apple-ios18.0" + ("-simulator" if sdk == "iphonesimulator" else "")
    flags = f"-target {target} -isysroot {sysroot} -fPIC"
    with tempfile.TemporaryDirectory(prefix="awi-codec-") as tmp:
        archive = Path(tmp) / "source.tar.xz"
        run("curl", "-fsSL", "--retry", "3", "--max-time", "100",
            f"https://ffmpeg.org/releases/ffmpeg-{VERSION}.tar.xz", "-o", archive)
        if hashlib.sha256(archive.read_bytes()).hexdigest() != SHA:
            raise RuntimeError("Unexpected FFmpeg source checksum")
        run("tar", "-xf", archive, "-C", tmp)
        src = Path(tmp) / ("ffmpeg-" + VERSION)
        run("./configure", "--enable-cross-compile", "--target-os=darwin",
            "--arch=" + ("aarch64" if arch == "arm64" else arch),
            "--cc=clang", "--as=clang " + flags, "--sysroot=" + sysroot,
            "--extra-cflags=" + flags, "--extra-ldflags=" + flags,
            "--disable-autodetect", "--disable-everything", "--disable-programs", "--disable-doc",
            "--disable-network", "--disable-debug", "--disable-shared", "--enable-static",
            "--disable-avdevice", "--disable-avfilter", "--disable-swresample", "--disable-x86asm",
            "--disable-videotoolbox", "--disable-audiotoolbox", "--disable-iconv",
            "--enable-small", "--enable-pic", "--enable-swscale", "--enable-avcodec", "--enable-avformat",
            "--enable-decoder=vc1,rawvideo", "--enable-demuxer=asf,avi", "--enable-parser=vc1",
            cwd=src)
        run("make", "-s", "-j", min(os.cpu_count() or 2, 4), cwd=src)
        obj = src / "AWIOverlay.o"
        run("clang", "-target", target, "-isysroot", sysroot, "-I", src,
            "-Oz", "-fPIC", "-c", BRIDGE / "OverlayCodec.c", "-o", obj)
        run("xcrun", "libtool", "-static", "-o", src / lib.name, obj,
            *(src / name / (name + ".a") for name in LIBS))
        shutil.copyfile(src / "COPYING.LGPLv2.1", out / "COPYING.LGPLv2.1")
        shutil.move(src / lib.name, lib)
        (out / arch).touch()
        print(sdk, arch, "static library bytes", lib.stat().st_size)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("sdk", choices=["iphoneos", "iphonesimulator"])
    args = parser.parse_args()
    prepare(args.sdk, "arm64" if args.sdk == "iphoneos" else platform.machine())
