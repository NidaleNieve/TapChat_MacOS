#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
{ echo 'import Foundation'; sed -n '/^struct Attachment:/,/^}/p' Sources/TapChat/Models.swift; } > "$work/Attachment.swift"
swiftc -O "$work/Attachment.swift" Sources/TapChat/Attachments.swift Scripts/review-attachments.swift -o "$work/measure"
/usr/bin/time -l "$work/measure"
