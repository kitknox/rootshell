#!/bin/bash
# Time the program-link observer in isolation, without PTY I/O or rendering.
# Usage: scripts/measure-terminal-output.sh [baseline-git-ref]
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/terminal-output.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

cat > "$scratch/main.swift" <<'SWIFT'
import Foundation

func measure(_ label: String, _ line: String) {
    let size = 16 * 1024 * 1024
    let block = 4096
    let text = String(repeating: line, count: size / line.utf8.count + 1)
    let data = Data(text.utf8.prefix(size))
    let chunks = stride(from: 0, to: size, by: block).map {
        data.subdata(in: $0..<($0 + block))
    }
    var samples: [Double] = []
    for run in 0...9 {
        let observer = TerminalURLRequestObserver { _ in fatalError("Unexpected URL") }
        let start = DispatchTime.now().uptimeNanoseconds
        for chunk in chunks { observer.consume(chunk) }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        if run > 0 { samples.append(Double(elapsed) / 1_000_000) }
    }
    let median = samples.sorted()[samples.count / 2]
    print(label, String(format: "%.2f ms", median))
}

let esc = "\u{1b}"
measure("Plain logs", "2026-01-01T19:24:00Z INFO service completed GET /health 200 in 16 milliseconds\r\n")
measure("Colored logs", "2026-01-01T19:24:00Z \(esc)[1;32mINFO\(esc)[0m service completed GET /health 200 in 16 milliseconds\r\n")
measure("Spinner", "\(esc)[2K\(esc)[38;5;208m⠹\(esc)[0m Loading \(esc)[38;5;244mRunning checks\(esc)[0m\r")
SWIFT

parser=rootshell/Core/Terminal/TerminalURLRequestParser.swift
search=rootshell/Core/Foundation/ByteSearch.swift
measure_output() {
    xcrun swiftc -O -whole-module-optimization "$1" "$2" "$scratch/main.swift" -o "$scratch/bench"
    "$scratch/bench"
}

echo "Median of 9 runs per workload, 16 MiB in 4 KiB chunks"
if [[ $# -gt 0 ]]; then
    baseline=$(git rev-parse --verify --end-of-options "$1^{commit}")
    git show "$baseline:$parser" > "$scratch/TerminalURLRequestParser.swift"
    git show "$baseline:$search" > "$scratch/ByteSearch.swift"
    echo "Baseline ($baseline)"
    measure_output "$scratch/TerminalURLRequestParser.swift" "$scratch/ByteSearch.swift"
fi
echo "Working tree"
measure_output "$parser" "$search"
