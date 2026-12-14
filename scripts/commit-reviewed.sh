#!/bin/bash
# commit-reviewed.sh -- the only sanctioned way to create a commit while Quality
# Gate is enabled for a repository.
#
# It re-verifies, immediately before committing, that the staged diff and HEAD
# are byte-for-byte the ones that passed the final Codex review. Any drift is
# refused and the stale approval is invalidated.
#
# Usage:
#   commit-reviewed.sh -m "<commit message>"
#   commit-reviewed.sh -F <file>              # message read from a file
#   commit-reviewed.sh --message-file <file>  # same as -F
#   commit-reviewed.sh --stdin                # message read from stdin
#
# Optional:
#   --no-verify        pass through to git commit (only if the repo needs it)
#   --docs-only        commit without a review or an approval, but only when
#                      every staged file is documentation (a regular *.md,
#                      *.markdown, *.rst or *.adoc file that is not an agent
#                      instruction; see qg_staged_non_docs). Refused when
#                      anything else is staged.
#
# Exit codes: 0 committed, 1 refused/failed, 2 precondition failure.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./quality-gate-state.sh
. "$SCRIPT_DIR/quality-gate-state.sh"

MSG=""
MSG_FILE=""
READ_STDIN=0
NO_VERIFY=0
DOCS_ONLY=0

while [ $# -gt 0 ]; do
  case "$1" in
    -m|--message)      MSG="${2:-}"; shift 2 ;;
    -F|--message-file) MSG_FILE="${2:-}"; shift 2 ;;
    --stdin)           READ_STDIN=1; shift ;;
    --no-verify)       NO_VERIFY=1; shift ;;
    --docs-only)       DOCS_ONLY=1; shift ;;
    -h|--help)         sed -n '3,23p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) qg_err "Unknown argument: $1"; exit 2 ;;
  esac
done

# --- 1. Quality Gate must be ON ---------------------------------------------
qg_require_repo
if ! qg_is_enabled; then
  qg_err "Quality Gate is not enabled for this repository."
  qg_err "Use the normal git workflow, or run /qg:enable first."
  exit 2
fi

# --- resolve the commit message ---------------------------------------------
if [ "$READ_STDIN" -eq 1 ]; then
  MSG="$(cat)"
elif [ -n "$MSG_FILE" ]; then
  [ -f "$MSG_FILE" ] || { qg_err "Message file not found: $MSG_FILE"; exit 2; }
  MSG="$(cat "$MSG_FILE")"
fi

if [ -z "${MSG//[[:space:]]/}" ]; then
  qg_err "A commit message is required (-m, -F <file>, or --stdin)."
  exit 2
fi

# --- documentation-only check -------------------------------------------------
# Sets QG_STAGED_COUNT to the number of staged paths and QG_NON_DOCS to the
# staged paths that are NOT plain documentation (one per line, indented).
#
# Documentation is a regular, non-executable file named *.md, *.markdown, *.rst
# or *.adoc (any case). Markdown that instructs an agent is code, so these are
# not documentation: CLAUDE.md, CLAUDE.local.md, AGENTS.md, AGENTS.override.md,
# AGENT.md, GEMINI.md, SKILL.md, copilot-instructions.md, and anything under a
# dot-directory (.claude/, .github/, ...) or under a skills/, commands/ or
# agents/ directory. This is a list of known names, not a guarantee.
#
# Renames are split into a deletion and an addition, so renaming a code file to
# README.md still lists the code file. Submodule changes are always listed.
#
# The index is read with plumbing (diff-index) on purpose. `git diff` honours
# diff.relative, which hides every staged path outside the current directory,
# while `git commit` commits the whole index.
qg_staged_non_docs() {
  local meta path old new status lower doc base
  QG_STAGED_COUNT=0
  QG_NON_DOCS=""
  # No HEAD yet (first commit): compare against the empty tree.
  base=$(git rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null) \
    || base=$(git hash-object -t tree /dev/null 2>/dev/null) || base=""
  while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
    QG_STAGED_COUNT=$((QG_STAGED_COUNT + 1))
    # meta = ":<old mode> <new mode> <old sha> <new sha> <status>"
    read -r old new _ _ status <<EOF
$meta
EOF
    old="${old#:}"
    doc=1
    case "$status" in A|M|D) ;; *) doc=0 ;; esac
    case "$old" in 100644|000000) ;; *) doc=0 ;; esac
    case "$new" in 100644|000000) ;; *) doc=0 ;; esac
    lower=$(printf '%s' "$path" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    case "/$lower" in
      */.*/*|*/skills/*|*/commands/*|*/agents/*) doc=0 ;;
    esac
    case "${lower##*/}" in
      claude.md|claude.local.md|agents.md|agents.override.md|agent.md) doc=0 ;;
      gemini.md|skill.md|copilot-instructions.md) doc=0 ;;
      *.md|*.markdown|*.rst|*.adoc) ;;
      *) doc=0 ;;
    esac
    [ "$doc" -eq 1 ] || QG_NON_DOCS="${QG_NON_DOCS}  ${path}"$'\n'
  done < <(git diff-index --cached --raw --no-renames --ignore-submodules=none -z "$base")
}

# --- commit ------------------------------------------------------------------
# qg_commit_and_exit reviewed|docs-only
qg_commit_and_exit() {
  local kind="$1" tmp_msg rc new_sha new_sha_full
  local -a git_args
  tmp_msg=$(mktemp "${TMPDIR:-/tmp}/qg-commit-msg.XXXXXX") || { qg_err "mktemp failed."; exit 1; }
  printf '%s\n' "$MSG" > "$tmp_msg"

  git_args=(commit -F "$tmp_msg" --cleanup=strip)
  [ "$NO_VERIFY" -eq 1 ] && git_args+=(--no-verify)

  if git "${git_args[@]}"; then
    new_sha=$(git rev-parse --short HEAD 2>/dev/null)
    new_sha_full=$(git rev-parse HEAD 2>/dev/null)
    rm -f "$tmp_msg"
    # Approval is single-use, and HEAD has moved: any approval is stale now.
    qg_remove_approval
    if [ "$kind" = "docs-only" ]; then
      printf '\nDocumentation-only commit created.\n'
    else
      printf '\nReviewed commit created.\n'
    fi
    printf '  SHA:     %s\n' "$new_sha"
    printf '  Full:    %s\n' "$new_sha_full"
    printf '  Message: %s\n' "$(printf '%s' "$MSG" | head -n1)"
    if [ "$kind" = "docs-only" ]; then
      printf '  Codex review: skipped (documentation only).\n'
    else
      printf '  Approval marker consumed.\n'
    fi
    exit 0
  else
    rc=$?
    rm -f "$tmp_msg"
    if [ "$kind" = "docs-only" ]; then
      qg_err "git commit failed (exit ${rc}). Nothing was committed."
    else
      qg_err "git commit failed (exit ${rc}). Invalidating the Quality Gate approval so it cannot be reused."
      qg_remove_approval
      qg_err "Re-run /qg:gate after resolving the failure."
    fi
    exit 1
  fi
}

# --- documentation-only path: no review, no approval --------------------------
if [ "$DOCS_ONLY" -eq 1 ]; then
  qg_staged_non_docs
  if [ "$QG_STAGED_COUNT" -eq 0 ]; then
    qg_err "Nothing is staged. Refusing to create an empty commit."
    exit 1
  fi
  if [ -n "$QG_NON_DOCS" ]; then
    {
      printf 'ERROR: --docs-only refused: the staged changes are not documentation only.\n\n'
      printf 'Not documentation:\n%s\n' "$QG_NON_DOCS"
      printf 'Documentation is a regular *.md, *.markdown, *.rst or *.adoc file. Agent\n'
      printf 'instructions are code: CLAUDE.md, AGENTS.md, GEMINI.md, SKILL.md, and files\n'
      printf 'under a dot-directory or under skills/, commands/ or agents/.\n\n'
      printf 'Nothing was committed. Run /qg:gate to review the staged changes.\n'
    } >&2
    exit 1
  fi
  qg_commit_and_exit docs-only
fi

# --- 2. approval marker must exist ------------------------------------------
MARKER=$(qg_approval_marker) || { qg_err "Could not resolve the approval marker path."; exit 2; }
if [ ! -f "$MARKER" ]; then
  cat >&2 <<'MSGX'
ERROR: No Quality Gate approval found.

Run /qg:gate to test, review with Codex, and approve the exact diff
before committing.
MSGX
  exit 1
fi

APPROVED_HEAD=$(sed -n 's/^head=//p' "$MARKER" | head -n1)
APPROVED_DIFF=$(sed -n 's/^diff_sha256=//p' "$MARKER" | head -n1)

if [ -z "$APPROVED_HEAD" ] || [ -z "$APPROVED_DIFF" ]; then
  qg_err "The Quality Gate approval marker is malformed. Refusing to commit."
  qg_remove_approval
  exit 1
fi

# --- staged changes must still exist ----------------------------------------
if ! qg_has_staged_changes; then
  qg_err "Nothing is staged. Refusing to create an empty commit."
  qg_remove_approval
  exit 1
fi

# --- 3/4. current state ------------------------------------------------------
CURRENT_HEAD=$(qg_head_sha)
CURRENT_DIFF=$(qg_staged_diff_sha) || { qg_err "Could not hash the staged diff."; exit 1; }

# --- 5. HEAD comparison ------------------------------------------------------
if [ "$CURRENT_HEAD" != "$APPROVED_HEAD" ]; then
  cat >&2 <<'MSGX'
ERROR: HEAD changed after Codex approval.

The previous review approval is no longer valid.
MSGX
  printf 'Approved HEAD: %s\nCurrent  HEAD: %s\n' "$APPROVED_HEAD" "$CURRENT_HEAD" >&2
  qg_remove_approval
  exit 1
fi

# --- 6. staged diff comparison ----------------------------------------------
if [ "$CURRENT_DIFF" != "$APPROVED_DIFF" ]; then
  cat >&2 <<'MSGX'
ERROR: The staged diff changed after Codex approval.

Run /qg:gate again before committing.
MSGX
  printf 'Approved diff sha256: %s\nCurrent  diff sha256: %s\n' "$APPROVED_DIFF" "$CURRENT_DIFF" >&2
  qg_remove_approval
  exit 1
fi

qg_commit_and_exit reviewed
