#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
# SwiftParser and SwiftSyntax ship in the selected Xcode toolchain.
host="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host"
exec xcrun swift -I "$host" -L "$host" scripts/check-ui.swift
