#!/usr/bin/env bash
# Switch the planted bugs between their broken and fixed versions.
#   ./bugs/toggle.sh all broken    reset everything before a recording
#   ./bugs/toggle.sh 2 fixed       apply one fix
set -euo pipefail
usage="usage: ./bugs/toggle.sh 1|2|3|4|all broken|fixed"
bug=${1:?$usage}
state=${2:?$usage}
case $bug in 1|2|3|4|all) ;; *) echo "$usage"; exit 1 ;; esac
case $state in broken|fixed) ;; *) echo "$usage"; exit 1 ;; esac

here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
for dir in "$here"/*/; do
  name=$(basename "$dir")
  [ "$bug" = all ] || [ "${name%%-*}" = "$bug" ] || continue
  (cd "$dir$state" && find . -type f) | while read -r f; do
    cp "$dir$state/$f" "$root/$f"
    printf '%-24s %-40s -> %s\n' "$name" "${f#./}" "$state"
  done
done
