#!/usr/bin/env bash
# Locate the design store for the current checkout without creating it.
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source "$script_dir/../lib/project-scope.sh"

if ! scope_key=$(PROJECT_ROOT="$PWD" octo_project_scope_key); then
    printf '%s\n' 'Cannot identify the current project for design storage.' >&2
    exit 1
fi
printf '%s\n' "${HOME:?HOME is required}/.claude-octopus/designs/by-project/$scope_key"
