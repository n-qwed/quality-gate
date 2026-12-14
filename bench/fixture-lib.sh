# Shared by the make-fixture*.sh scripts. Source it; do not run it.

# fixture_start <dest>: replace <dest> with an empty Git repository. The
# destination is removed first, so anything but an earlier fixture is refused.
fixture_start() {
  D="$1"
  if [ -e "$D" ] && [ ! -f "$D/.git/qg-bench-fixture" ] \
     && ! grep -qs '"name": "orders-service"' "$D/package.json"; then
    echo "Refusing to replace $D: it is not a benchmark fixture." >&2
    exit 1
  fi
  rm -rf "$D"
  mkdir -p "$D"
  git -C "$D" init -q -b main
  : > "$D/.git/qg-bench-fixture"
}

# fixture_commit <message>: commit everything in the fixture.
fixture_commit() {
  git -C "$D" add -A
  git -C "$D" -c user.name=dev -c user.email=dev@example.com -c core.hooksPath=/dev/null \
    commit -q -m "$1"
}

# fixture_discard_changes: drop the uncommitted change set of a fixture that
# another fixture builds on.
fixture_discard_changes() {
  git -C "$D" checkout -q -- .
  git -C "$D" clean -qfd
}

# fixture_enable_gate: turn the Quality Gate on for this throwaway repo only.
fixture_enable_gate() {
  : > "$(git -C "$D" rev-parse --absolute-git-dir)/quality-gate-enabled"
}
