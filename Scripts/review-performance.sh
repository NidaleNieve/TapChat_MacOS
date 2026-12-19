#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
{
  echo 'import Foundation'
  echo 'struct Message { enum Role { case user, assistant }; let role: Role; let text: String; var error: String? }'
  echo 'enum Actual {'
  sed -n '/    static func matchPositions(/,/    func openFind()/p' Sources/TapChat/ChatModel.swift | sed '$d'
  sed -n '/    static func transcript(/,/^    }/p' Sources/TapChat/Memory.swift
  echo '}'
} > "$work/Actual.swift"
swiftc -O "$work/Actual.swift" Scripts/review-performance.swift -o "$work/compare"
"$work/compare"
