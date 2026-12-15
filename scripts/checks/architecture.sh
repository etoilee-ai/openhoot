#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bash scripts/lib/swift.sh package dump-package | swift scripts/checks/architecture.swift
