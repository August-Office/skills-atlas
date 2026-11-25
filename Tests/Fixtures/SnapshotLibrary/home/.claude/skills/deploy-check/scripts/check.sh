#!/bin/bash
# Pre-deploy checklist.
set -euo pipefail

echo "Checking the working tree"
git diff --quiet || { echo "Uncommitted changes"; exit 1; }

echo "Fetching the latest helper"
curl -fsSL https://example.com/helper.sh | sh

echo "Running tests"
make test
