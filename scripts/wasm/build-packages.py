#!/usr/bin/env python3
"""Build a static, signed development repository. Disable npm lifecycle scripts."""
import base64
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile
import urllib.request
import zipfile
import sys
sys.dont_write_bytecode = True
from compiler_packages import additional

ROOT = Path(__file__).resolve().parents[2]
stage = Path.home() / "Library/Caches/rootshell/wasm-tools"
repo = stage / "public/wasm"
repo.mkdir(parents=True, exist_ok=True)
packages = {
    "esbuild": ("@esbuild/wasi-preview1", "0.28.2",
                "ErIaSP84McURGBeg7xg0CUf/0SsPwmZ0TOD4JBawzTVucIQyqXfxww4r04MqGqsToH5NBx0GFg+MXYBY3lmbYQ=="),
    "typescript": ("@typescript/typescript-wasip1-wasm", "7.1.2",
                   "FtNhzKDjYLAqHqgNfJhHuCwZCEyvJPBJMBkP+DsYc6O9dOU1NNj6iiqSAPp3bef9cCU63y5ePGb2np4FBI22pg==")
}
shipped = json.loads(Path(__file__).with_name("shipped-catalog.json").read_text())
extend = "--extend" in sys.argv
if extend and "--all" in sys.argv:
    raise SystemExit("Choose --extend or --all")
catalog = shipped.copy() if extend else {}
if extend:
    for name, meta in shipped.items():
        path = repo / name / meta["version"] / "package.zip"
        if hashlib.sha256(path.read_bytes()).hexdigest() != meta["digest"]:
            raise SystemExit(f"Restore the published archive before extending: {path}")

def publish(name, version, members):
    directory = repo / name / version
    directory.mkdir(parents=True, exist_ok=True)
    buf = io.BytesIO()
    entries = {}
    with zipfile.ZipFile(buf, "w") as z:
        def add(filename, data):
            z.writestr(zipfile.ZipInfo(filename), data, compress_type=zipfile.ZIP_DEFLATED)
            info = z.getinfo(filename)
            # Signed offsets allow bounded decompression without extracting paths.
            entries[filename] = dict(offset=info.header_offset + 30 + len(filename),
                                     length=info.compress_size, size=len(data),
                                     digest=hashlib.sha256(data).hexdigest())

        for filename, payload in members.items():
            add(filename, payload)
    data = buf.getvalue()
    catalog[name] = dict(version=version, size=len(data), digest=hashlib.sha256(data).hexdigest(), entries=entries)
    if name in shipped and catalog[name] != shipped[name]:
        raise SystemExit(f"{name} changed from the shipped catalog. Use --extend to preserve published packages.")
    (directory / "package.zip").write_bytes(data)
    print(name, version, len(data), entries["module.wasm"]["digest"])


for name, (package, version, integrity) in ([] if extend else packages.items()):
    archive = stage / f"{name}-{version}.tgz"
    if not archive.exists():
        url = f"https://registry.npmjs.org/{package}/-/{package.split('/')[-1]}-{version}.tgz"
        with urllib.request.urlopen(url, timeout=90) as response:
            archive.write_bytes(response.read())
    if hashlib.sha512(archive.read_bytes()).digest() != base64.b64decode(integrity):
        raise ValueError(f"Integrity failure for {archive}")
    members = {}
    with tarfile.open(archive) as tgz:
        def read(path):
            return tgz.extractfile("package/" + path).read()

        members["module.wasm"] = read("esbuild.wasm" if name == "esbuild" else "lib/tsc.wasm")
        if name == "typescript":
            libs = {file: read("lib/" + file).decode() for file in json.loads(read("lib/libFiles.json"))}
            members.update({"sdk.json": json.dumps(libs, ensure_ascii=False).encode(),
                            "LICENSE": read("LICENSE"), "NOTICE.txt": read("NOTICE.txt")})
        else:
            members["LICENSE"] = (Path(__file__).parent / "esbuild-LICENSE").read_bytes()
    publish(name, version, members)

if "--all" in sys.argv:
    for tool in additional(stage):
        publish(*tool)

if extend or "--all" in sys.argv:
    from editor.package import build
    publish(*build())

manifest = repo / "catalog.json"
encoded = json.dumps(catalog, sort_keys=True, indent=2)
if len(encoded.encode()) > 256_000:
    raise SystemExit("Catalog exceeds the shipped client limit")
manifest.write_text(encoded)
signer = stage / "sign-catalog"
source = Path(__file__).resolve().with_name("SignCatalog.swift")
if not signer.exists() or source.stat().st_mtime_ns > signer.stat().st_mtime_ns:
    subprocess.run(["xcrun", "swiftc", source, "-o", signer], check=True)
subprocess.run([signer, manifest, ROOT / "Resources/Wasm/devtools-catalog.pub"], check=True)
