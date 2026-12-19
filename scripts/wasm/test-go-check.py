#!/usr/bin/env python3
"""Exercise the shipped checker against isolated Go packages with Wasmtime."""
from pathlib import Path
import json
import struct
import subprocess
import tempfile
import zipfile

repo = Path.home() / "Library/Caches/rootshell/wasm-tools/public/wasm"
version = json.loads((repo / "catalog.json").read_bytes())["go"]["version"]
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    root = work / "root"
    compiler = work / "check.wasm"
    with zipfile.ZipFile(repo / "go" / version / "package.zip") as package:
        compiler.write_bytes(package.read("check.wasm"))
        sdk = package.read("sdk.bin")
    size, = struct.unpack_from("<I", sdk)
    for name, (offset, length) in json.loads(sdk[4:4+size]).items():
        if not name.startswith("usr/types/") or ".." in Path(name).parts:
            continue
        file = root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(sdk[4+size+offset:4+size+offset+length])

    def write(name, text):
        file = root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    def check(file, expected=None):
        result = subprocess.run(["wasmtime", "run", "-C", "cache=n", "--dir", f"{root}::/", compiler, file],
                                capture_output=True, text=True, timeout=20)
        if expected is None:
            assert result.returncode == 0 and not result.stderr, result.stderr
        else:
            assert result.returncode == 1 and expected in result.stderr, result.stderr
        return result.stderr

    write("app/go.mod", "module example.org/app\nreplace example.org/dep => ../dep\n")
    write("dep/go.mod", "module example.org/dep\n")
    write("dep/dep.go", "package dep\nconst Answer = 42\n")
    write("app/internal/values/values.go", "package values\nconst V = 5\n")
    write("app/shared_unix.go", "//go:build unix\n\npackage app\nconst local = 3\n")
    write("app/shared_windows.go", "package app\nconst local = 7\n")
    write("app/shared_test.go", "package app\nimport \"testing\"\nfunc TestLocal(t *testing.T) { _ = local }\n")
    write("app/data.go", """package app
import (
    "encoding/json"
    "net/http"
    "example.org/app/internal/values"
    "example.org/dep"
)
var code = http.StatusOK + local + values.V + dep.Answer
var _, _ = json.Marshal(code)
""")
    check("app/data.go")
    check("app/shared_test.go")
    write("app/errors.go", 'package app\nvar bad int = "s"\n')
    check("app/errors.go", "cannot use")
    write("app/errors.go", 'package app\nimport "example.org/notdownloaded"\nvar a = notdownloaded.Value\n')
    log = check("app/errors.go", "unavailable offline")
    assert "undefined:" not in log
    write("app/errors.go", "package app\nvar bad = )\n")
    check("app/errors.go", "expected")
    print("Go package, test file, build tags, local imports, replacement, unavailable import and error checks passed")
