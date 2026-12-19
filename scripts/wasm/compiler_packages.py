"""Pinned compiler modules and read-only SDK images for the developer catalog."""
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import struct
import subprocess
import tarfile
import urllib.request
import zipfile


def download(path, url, digest):
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists():
        with urllib.request.urlopen(url, timeout=120) as response:
            data = response.read()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f"Unexpected upstream bytes at {url}")
        path.write_bytes(data)
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"Integrity failure for {path}")
    return data


def sdk(files):
    # Filename -> offset, length. No filesystem extraction on the device.
    content = bytearray()
    index = {}
    for name, data in sorted(files.items()):
        if ".." in Path(name).parts or name.startswith("/"):
            raise ValueError(name)
        index[name] = (len(content), len(data))
        content.extend(data)
    header = json.dumps(index, separators=(",", ":")).encode()
    return struct.pack("<I", len(header)) + header + content


def llvm(root):
    version = "22.0.0-git20695-13"
    name = f"clang-{version}.tgz"
    data = download(root / f"yowasp-{name}", f"https://registry.npmjs.org/@yowasp/clang/-/{name}",
                    "1fb5582be2ef27b0d2452ea5972b59bbc64b6cbbf99c33c4ac3510c60f3f56d6")
    with tarfile.open(fileobj=io.BytesIO(data)) as package:
        module = package.extractfile("package/gen/llvm.core.wasm").read()
        with tarfile.open(fileobj=package.extractfile("package/gen/llvm-resources.tar")) as resources:
            files = {"usr/" + f.name: resources.extractfile(f).read() for f in resources if f.isfile()}
    license_text = download(root / "LICENSE", "https://raw.githubusercontent.com/llvm/llvm-project/llvmorg-22.1.6/llvm/LICENSE.TXT",
                            "8d85c1057d742e597985c7d4e6320b015a9139385cff4cbae06ffc0ebe89afee")
    wasi_license = download(root / "WASI-LICENSE", "https://raw.githubusercontent.com/WebAssembly/wasi-libc/main/LICENSE",
                            "2711a8b5a5cdfef0e639f96c1aca12ae23d7d64a02d0507f1bdf14d2b27bbc3a")
    return "22.1.6", {"module.wasm": module, "sdk.bin": sdk(files), "LICENSE": license_text,
                       "WASI-LICENSE": wasi_license}


def python(root):
    data = download(root / "python.zip",
                    "https://github.com/brettcannon/cpython-wasi-build/releases/download/v3.15.3/python-3.15.3-wasi_sdk-33.zip",
                    "5c16423350e8ea3fc91d197ba17a3bff79e3ff17e4378c8e47f8f69be277ae09")
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        files = {"usr/local/" + name: z.read(name) for name in z.namelist() if name.startswith("lib/") and name.endswith(".py")}
        return "3.15.3", {"module.wasm": z.read("python.wasm"), "sdk.bin": sdk(files), "LICENSE": z.read("LICENSE")}


def go(root):
    root.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, GOOS="wasip1", GOARCH="wasm", CGO_ENABLED="0", GOWORK="off", GOFLAGS="")
    def tool(*args):
        return subprocess.check_output(["go", *args], cwd=root, env=env, text=True).strip()
    if tool("env", "GOVERSION") != "go1.27.4":
        raise ValueError("Use Go 1.27.4 for the pinned WASI toolchain")
    goroot = Path(tool("env", "GOROOT"))
    license_path = next(d / "LICENSE" for d in (goroot, goroot.parent) if (d / "LICENSE").exists())
    entries = {"LICENSE": license_path.read_bytes()}
    for cmd, entry in [("compile", "module.wasm"), ("link", "link.wasm")]:
        binary = root / f"{cmd}.trim.wasm"
        tool("build", "-trimpath", "-ldflags=-s -w -buildid=", "-o", str(binary), "cmd/" + cmd)
        entries[entry] = binary.read_bytes()
    libs = tool("list", "-trimpath", "-export", "-deps", "-f", "{{if .Export}}{{.ImportPath}} {{.Export}}{{end}}", "fmt")
    files = {}
    config = []
    for line in libs.splitlines():
        name, path = line.split(" ", 1)
        key = f"usr/go/{len(files)}.a"
        files[key] = Path(path).read_bytes()
        config.append(f"packagefile {name}=/{key}\n")
    files["usr/go/importcfg"] = "".join(config).encode()
    # The checker models Go source projects, independently of the WASI linker.
    # Include only compiler export data, never executable host object code.
    check = root / "go-check.wasm"
    tool("build", "-trimpath", "-ldflags=-s -w -buildid=", "-o", str(check),
         str(Path(__file__).resolve().parent / "gocheck/main.go"))
    entries["check.wasm"] = check.read_bytes()
    env.update(GOOS="linux", GOARCH="arm64")
    for line in tool("list", "-trimpath", "-export", "-f", "{{if .Export}}{{.ImportPath}} {{.Export}}{{end}}", "std").splitlines():
        name, archive = line.split(" ", 1)
        if name.startswith(("internal/", "vendor/", "cmd/")):
            continue
        with open(archive, "rb") as handle:
            header = handle.read(68)
            if not header.startswith(b"!<arch>\n__.PKGDEF"):
                raise ValueError("Unexpected archive format for " + name)
            files["usr/types/" + name + ".a"] = header + handle.read(int(header[56:66]))
    entries["sdk.bin"] = sdk(files)
    return "1.27.4.1", entries


def swift(root):
    data = download(root / "live-codes-swift-wasm-0.1.0.tgz",
                    "https://registry.npmjs.org/@live-codes/swift-wasm/-/swift-wasm-0.1.0.tgz",
                    "b1cce23311377901d09df9737b6e0f55293ee44313180b41113bfbf03764a437")
    with tarfile.open(fileobj=io.BytesIO(data)) as package:
        def read(name):
            return package.extractfile("package/" + name).read()
        with tarfile.open(fileobj=io.BytesIO(read("toolchain/swift-sysroot-core.tar.gz"))) as libs:
            files = {"usr/" + f.name.removeprefix("./"): libs.extractfile(f).read() for f in libs if f.isfile()}
        license_text = download(root / "SWIFT-LICENSE",
            "https://raw.githubusercontent.com/swiftlang/swift/swift-6.3.3-RELEASE/LICENSE.txt",
            "770af8291f708538d8ff885a0bbc4e045cd700531741c4f99528d435c14d7f55")
        # Restore the matching WASI Foundation modules omitted by the core
        # distribution. Do not copy Apple device SDKs or native frameworks.
        sdk_url = ("https://download.swift.org/swift-6.3.3-release/wasm-sdk/swift-6.3.3-RELEASE/"
                   "swift-6.3.3-RELEASE_wasm.artifactbundle.tar.gz")
        official = download(root / "swift-sdk.tar.gz", sdk_url,
                            "cabfa08b73bb8ac783927ecd15fa386e99d0c139c5f232445067bcf58379cae7")
        prefix = "wasm32-unknown-wasip1/swift.xctoolchain/usr/lib/swift_static/wasi/"
        with tarfile.open(fileobj=io.BytesIO(official)) as full:
            for entry in full:
                if not entry.isfile() or prefix not in entry.name:
                    continue
                filename = entry.name.split(prefix, 1)[1]
                if not any(part in filename for part in ("Foundation", "XCTest")):
                    continue
                if filename.endswith((".a", ".swiftmodule", ".swiftinterface")):
                    files.setdefault("usr/swift/lib/swift_static/wasi/" + filename, full.extractfile(entry).read())
        archives = {key: files.pop(key) for key in list(files) if key.endswith((".o", ".a"))}
        return "6.3.3.1", {
            "module.wasm": gzip.decompress(read("toolchain/swift-frontend.wasm.gz")),
            "link.wasm": gzip.decompress(read("toolchain/wasm-ld.wasm.gz")),
            "sdk.bin": sdk(files), "link-sdk.bin": sdk(archives), "LICENSE": license_text, "MIT": read("LICENSE"),
            "THIRD-PARTY-NOTICES.md": read("THIRD-PARTY-NOTICES.md"),
            "LLVM-LICENSE": (root.parent / "llvm/LICENSE").read_bytes(),
            "WASI-LICENSE": (root.parent / "llvm/WASI-LICENSE").read_bytes()
        }


def rust(root):
    data = download(root / "ai-ecoverse-wasi-rustc-1.98.1-10.tgz",
                    "https://registry.npmjs.org/@ai-ecoverse/wasi-rustc/-/wasi-rustc-1.98.1-10.tgz",
                    "255ab2388ce878a10a9f3247a8b5089feccde15daf9a9b554ae887dddf4cdf7e")
    with tarfile.open(fileobj=io.BytesIO(data)) as package:
        files = {"usr/" + f.name.removeprefix("package/"): package.extractfile(f).read()
                 for f in package if f.isfile() and f.name.startswith("package/lib/rustlib/wasm32-wasip1/")}
        return "1.98.1", {
            "module.wasm": package.extractfile("package/bin/rustc.wasm").read(),
            "sdk.bin": sdk(files), "LICENSE": package.extractfile("package/LICENSE").read(),
            "THIRD-PARTY-NOTICES.md": package.extractfile("package/THIRD-PARTY-NOTICES.md").read()
        }


def additional(stage):
    for name, build, directory in (("llvm", llvm, "llvm"), ("python", python, "py"), ("go", go, "go"),
                                   ("swift", swift, "swift"), ("rust", rust, "rust")):
        version, entries = build(stage / "upstream" / directory)
        yield name, version, entries
