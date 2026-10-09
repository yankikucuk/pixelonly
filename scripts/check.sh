#!/usr/bin/env bash
# Runs every check the project relies on: formatting lint, a build that
# treats warnings as errors, and the full test suite.
#
# Usage: scripts/check.sh
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

echo "==> Lint (swift format, rules in .swift-format)"
swift format lint --strict --recursive Sources Tests Package.swift

echo "==> Build with warnings as errors"
swift build --build-tests -Xswiftc -warnings-as-errors

echo "==> Tests"
swift test

echo "All checks passed."
