#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Fails if Package.swift has a branch or revision dependency. SwiftPM refuses
# to resolve a package required by version that depends on one, so a tagged
# release of Swift-GitHub must use version requirements only.
set -eu
manifest=$(swift package dump-package)
if printf '%s' "$manifest" | grep -Eq '"(branch|revision)"[[:space:]]*:'; then
    echo "error: Package.swift has a branch or revision dependency; use a version requirement." >&2
    exit 1
fi
echo "All dependencies use version requirements."
