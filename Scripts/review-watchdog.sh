#!/bin/bash
# Compare two real Runners.swift files without opening a chat or launching a CLI.
set -euo pipefail
work=$(mktemp -d)
for path in "$@"; do
    {
        echo 'import Foundation'
        sed -n '/^final class Watchdog {/,/^}/p' "$path"
        cat <<'SWIFT'
final class Request {
    var timer: Watchdog?
    func run() {
        timer = Watchdog(seconds: 180) { self.finish() }
        for _ in 0..<100 { timer?.kick() }
        finish()
    }
    func finish() { timer?.stop() }
}
final class Probe {
    weak var request: Request?
    init() {
        let r = Request()
        request = r
        r.run()
    }
}
let start = DispatchTime.now().uptimeNanoseconds
let probes = (0..<100).map { _ in Probe() }
let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
print("100 simulated replies, 100 events per reply, ms",elapsed,"owners still retained", probes.filter { $0.request != nil }.count)
SWIFT
    } > "$work/main.swift"
    swiftc -O "$work/main.swift" -o "$work/timing"
    for i in {1..5}; do "$work/timing"; done
done
