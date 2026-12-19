#!/usr/bin/env python3
"""Run the built-in mux commands with an isolated PATH, without installing any tools."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "rootshell"
mux = app / "Features/Multiplexer"

# The app extends PATH with system directories. Omit only that prefix so the
# test cannot accidentally attach to a developer's own multiplexer.
source = r"""
import Foundation
let launches: [MuxAutoStart] = [
    .tmux(sessionName: "work", controlMode: false),
    .tmux(sessionName: "work", controlMode: true),
    .herdr(sessionName: nil),
    .herdr(sessionName: "work"),
    .zmx(sessionName: "work"),
]
for launch in launches {
    precondition(launch.command.contains(LoginShellCommand.pathPrefix))
    print(launch.command.replacingOccurrences(of: LoginShellCommand.pathPrefix, with: ""))
}
"""
expected = ["tmux new-session -A -s work", "tmux -CC new-session -A -s work",
            "herdr", "herdr --session work", "zmx attach work"]

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    main = root / "main.swift"
    main.write_text(source)
    subprocess.run(["swiftc", app / "Core/Shell/LoginShellCommand.swift", mux / "MuxSessionTarget.swift",
                    mux / "MuxAutoStartFallback.swift", main, "-o", root / "commands"], check=True)
    commands = subprocess.check_output([root / "commands"], text=True).splitlines()
    assert len(commands) == len(expected)
    (root / "sh").symlink_to("/bin/sh")
    env = {"HOME": directory, "PATH": directory, "ZMX_SESSION_PREFIX": "prefix-"}

    for command, args in zip(commands, expected):
        binary = args.split()[0]
        for shell in ("", "/bin/sh"):
            result = subprocess.check_output(["/bin/sh", "-c", command], env={**env, "SHELL": shell},
                                             input=b"echo shell-ready\n", timeout=5)
            assert result == f"\r\nrootshell: {binary} not found. Starting a shell.\r\nshell-ready\n".encode(), result

        tool = root / binary
        tool.write_text('#!/bin/sh\nif [ "${0##*/}" = zmx ]; then [ -z "$ZMX_SESSION_PREFIX" ] || exit 1; fi\n'
                        'echo "${0##*/}" "$@"\nexit "$STATUS"\n')
        tool.chmod(0o700)
        for status in (0, 42):
            result = subprocess.run(["/bin/sh", "-c", command], env={**env, "STATUS": str(status)},
                                    input=b"echo unexpected-shell\n", capture_output=True, timeout=5)
            assert result.returncode == status and result.stdout == (args + "\n").encode(), result
        tool.unlink()
        print(f"PASS {args} (missing, present, exit 42)")
