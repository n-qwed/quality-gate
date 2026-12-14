#!/bin/bash
# Quality Gate installation verification. Uses a throwaway repo; no real repo is touched.
set -uo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QG="$PLUGIN_ROOT/scripts"
HOOK="$PLUGIN_ROOT/hooks-handlers/block-unreviewed-commit.sh"
TMPROOT=$(mktemp -d "${TMPDIR:-/tmp}/qg-verify.XXXXXX")
REPO="$TMPROOT/repo"
PASS=0; FAIL=0

ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
chk()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected=$3 got=$2)"; fi; }

# hook_decision <cwd> <command>  -> prints allow|deny|none
hook_decision() {
  local out
  out=$(jq -n --arg c "$1" --arg cmd "$2" \
        '{session_id:"t",transcript_path:"/dev/null",cwd:$c,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$cmd}}' \
        | "$HOOK" 2>/dev/null)
  if [ -z "$out" ]; then printf 'none\n'; return; fi
  printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "none"'
}

printf '\n== setup ==\n'
mkdir -p "$REPO"; cd "$REPO" || exit 1
git init -q -b main .
git config user.email qg@test.local
git config user.name  "QG Test"
printf 'v1\n' > app.txt
git add app.txt
git commit -qm "init"
ok "temp repo created at $REPO"

printf '\n== 1. installed files ==\n'
for f in "$PLUGIN_ROOT/.claude-plugin/plugin.json" \
         "$PLUGIN_ROOT/hooks/hooks.json" \
         "$PLUGIN_ROOT/skills/gate/SKILL.md" \
         "$PLUGIN_ROOT/skills/quick/SKILL.md" \
         "$PLUGIN_ROOT/skills/standard/SKILL.md" \
         "$PLUGIN_ROOT/skills/enable/SKILL.md" \
         "$PLUGIN_ROOT/skills/disable/SKILL.md" \
         "$PLUGIN_ROOT/skills/status/SKILL.md"; do
  [ -f "$f" ] && ok "exists: ${f#$HOME/}" || bad "missing: $f"
done
for s in quality-gate-state.sh cmux-status.sh codex-review.sh approve-commit.sh commit-reviewed.sh clear-approval.sh; do
  [ -x "$QG/$s" ] && ok "executable: $s" || bad "not executable: $s"
done
[ -x "$HOOK" ] && ok "executable: hooks/block-unreviewed-commit.sh" || bad "hook not executable"
jq -e '[.hooks.PreToolUse[]?|select(.matcher=="Bash")|.hooks[]?.command]|index("\"${CLAUDE_PLUGIN_ROOT}/hooks-handlers/block-unreviewed-commit.sh\"")' \
   "$PLUGIN_ROOT/hooks/hooks.json" >/dev/null 2>&1 \
   && ok "plugin registers the PreToolUse Bash hook" || bad "plugin hooks.json does not register the hook"
jq -e '.name == "qg"' "$PLUGIN_ROOT/.claude-plugin/plugin.json" >/dev/null 2>&1 \
   && ok "plugin.json declares name qg" || bad "plugin.json name wrong"
# Skill content only substitutes the exact ${CLAUDE_PLUGIN_ROOT} text, so a
# shell default like ${CLAUDE_PLUGIN_ROOT:-...} always falls back.
if grep -rq 'CLAUDE_PLUGIN_ROOT:-' "$PLUGIN_ROOT/skills"; then
  bad "a skill uses \${CLAUDE_PLUGIN_ROOT:-...}, which is never substituted"
else
  ok "skills resolve paths without \${CLAUDE_PLUGIN_ROOT:-...}"
fi
for d in "$PLUGIN_ROOT"/skills/*/; do
  [ -x "$d../../scripts/quality-gate-state.sh" ] || bad "scripts not reachable from ${d#$PLUGIN_ROOT/}"
done

printf '\n== 2. default OFF ==\n'
"$QG/quality-gate-state.sh" enabled 2>/dev/null; chk "state: enabled exits non-zero when OFF" "$([ $? -ne 0 ] && echo yes || echo no)" "yes"
"$QG/quality-gate-state.sh" status | sed 's/^/        /'
chk "hook: OFF + git commit           -> allowed" "$(hook_decision "$REPO" 'git commit -m "x"')" "none"
chk "hook: non-repo cwd               -> allowed" "$(hook_decision "$TMPROOT" 'git commit -m "x"')" "none"

printf '\n== 3. enable ==\n'
chk "enable prints 'enabled'"          "$("$QG/quality-gate-state.sh" enable)" "enabled"
chk "enable is idempotent"             "$("$QG/quality-gate-state.sh" enable)" "already-enabled"
"$QG/quality-gate-state.sh" enabled && ok "state: enabled exits 0 when ON" || bad "state: enabled should exit 0"
MARKER=$("$QG/quality-gate-state.sh" marker-path)
case "$MARKER" in /*) ok "marker path is absolute: ${MARKER#$TMPROOT/}";; *) bad "marker path not absolute: $MARKER";; esac
case "$MARKER" in *.git/*) ok "marker lives inside the Git dir";; *) bad "marker is NOT inside the Git dir: $MARKER";; esac
chk "marker invisible to git status"   "$(git status --porcelain | wc -l | tr -d ' ')" "0"
chk "marker not tracked"               "$(git ls-files | grep -c quality-gate || true)" "0"

printf '\n== 4. hook while ON ==\n'
chk "direct git commit                 -> deny"  "$(hook_decision "$REPO" 'git commit -m "wip"')" "deny"
chk "git commit --amend                -> deny"  "$(hook_decision "$REPO" 'git commit --amend --no-edit')" "deny"
chk "git -C <path> commit              -> deny"  "$(hook_decision "$REPO" "git -C $REPO commit -m x")" "deny"
chk "git -c k=v commit                 -> deny"  "$(hook_decision "$REPO" 'git -c user.name=x commit -m x')" "deny"
chk "chained  ... && git commit        -> deny"  "$(hook_decision "$REPO" 'npm test && git commit -m x')" "deny"
chk "wrapper + smuggled git commit     -> deny"  "$(hook_decision "$REPO" "$QG/commit-reviewed.sh -m x && git commit -m y")" "deny"
chk "commit-reviewed.sh                -> allow" "$(hook_decision "$REPO" "$QG/commit-reviewed.sh -m 'fix: x'")" "allow"
chk "commit-reviewed.sh --docs-only    -> allow" "$(hook_decision "$REPO" "$QG/commit-reviewed.sh --docs-only -m 'docs: x'")" "allow"
chk "git status                        -> allowed" "$(hook_decision "$REPO" 'git status --short')" "none"
chk "git add                           -> allowed" "$(hook_decision "$REPO" 'git add app.txt')" "none"
chk "git log | grep commit             -> allowed" "$(hook_decision "$REPO" 'git log --oneline | grep commit')" "none"
chk "git commit-tree (not commit)      -> allowed" "$(hook_decision "$REPO" 'git commit-tree abc123')" "none"
chk "echo mentioning commit            -> allowed" "$(hook_decision "$REPO" 'echo building')" "none"

printf '\n== 4b. hook judges the directory the commit runs in ==\n'
OFF="$TMPROOT/off-repo"
mkdir -p "$OFF" && ( cd "$OFF" && git init -q -b main . )
HD="cd $OFF && git commit -m \"\$(cat <<'EOF'
fix(api): message with (parens) && cd $REPO
EOF
)\""
chk "cwd OFF, cd <ON> && git commit    -> deny"    "$(hook_decision "$OFF" "cd $REPO && git commit -m x")" "deny"
chk "cwd ON,  cd <OFF> && git commit   -> allowed" "$(hook_decision "$REPO" "cd $OFF && git commit -m \"fix(api): x\"")" "none"
chk "cwd ON,  git -C <OFF> commit      -> allowed" "$(hook_decision "$REPO" "git -C $OFF commit -m x")" "none"
chk "cwd OFF, git -C <ON> commit       -> deny"    "$(hook_decision "$OFF" "git -C $REPO commit -m x")" "deny"
chk "cwd non-repo, cd repo (relative)  -> deny"    "$(hook_decision "$TMPROOT" 'cd repo && git commit -m x')" "deny"
chk "cwd ON,  (cd <OFF> && commit)     -> allowed" "$(hook_decision "$REPO" "(cd $OFF && git commit -m x)")" "none"
chk "cwd ON,  (cd <OFF>); git commit   -> deny"    "$(hook_decision "$REPO" "(cd $OFF); git commit -m x")" "deny"
chk "cwd OFF, git commit; cd <ON>      -> allowed" "$(hook_decision "$OFF" "git commit -m x; cd $REPO")" "none"
chk "cwd OFF, quoted '&& cd <ON>'      -> allowed" "$(hook_decision "$OFF" "echo \"a && cd $REPO\" && git commit -m x")" "none"
chk "cwd ON,  heredoc msg, cd <OFF>    -> allowed" "$(hook_decision "$REPO" "$HD")" "none"
chk "cwd ON,  cd <OFF> && cd -         -> deny"    "$(hook_decision "$REPO" "cd $OFF && cd - && git commit -m x")" "deny"
chk "cwd ON,  cd \"\$VAR\" (unknown)      -> deny"    "$(hook_decision "$REPO" 'cd "$TARGET" && git commit -m x')" "deny"
chk "cwd ON,  cd <missing dir>         -> deny"    "$(hook_decision "$REPO" 'cd /nonexistent-qg-dir && git commit -m x')" "deny"
chk "cwd ON,  GIT_DIR=<OFF> git commit -> deny"    "$(hook_decision "$REPO" "GIT_DIR=$OFF/.git git commit -m x")" "deny"
chk "cwd ON,  git --git-dir=.. commit  -> deny"    "$(hook_decision "$REPO" "git --git-dir=$OFF/.git commit -m x")" "deny"
chk "cwd ON,  pushd <OFF> && commit    -> deny"    "$(hook_decision "$REPO" "pushd $OFF && git commit -m x")" "deny"
chk "cwd OFF, cd <ON> && wrapper       -> allow"   "$(hook_decision "$OFF" "cd $REPO && $QG/commit-reviewed.sh -m x")" "allow"
chk "cwd ON,  cd <OFF> && wrapper      -> allowed" "$(hook_decision "$REPO" "cd $OFF && $QG/commit-reviewed.sh -m x")" "none"
chk "cwd OFF, cd <ON> && 2>&1 commit   -> deny"    "$(hook_decision "$OFF" "cd $REPO && git commit -m x 2>&1")" "deny"
HD_F="cd $OFF && git commit -F - <<'EOF'
fix: body is data
- mentions git -C x commit, GIT_DIR=y, an unbalanced ) and cd $REPO
EOF"
HD_NEST="cd $OFF && git commit -m \"\$(cat <<'EOF'
a \"quoted\" word, a stray ) and cd $REPO
EOF
)\""
HD_NEST_ON="cd $REPO && git commit -m \"\$(cat <<'EOF'
a \"quoted\" word and a stray )
EOF
)\""
HD_FILE="cat > notes.sh <<'EOF'
git commit -m x
EOF"
HD_SHELL="bash <<'EOF'
git commit -m x
EOF"
chk "cwd ON,  -F - heredoc, cd <OFF>   -> allowed" "$(hook_decision "$REPO" "$HD_F")" "none"
chk "cwd ON,  nested quotes in \$(..)   -> allowed" "$(hook_decision "$REPO" "$HD_NEST")" "none"
chk "cwd OFF, nested quotes, cd <ON>   -> deny"    "$(hook_decision "$OFF" "$HD_NEST_ON")" "deny"
chk "cwd ON,  data heredoc w/ commit   -> deny"    "$(hook_decision "$REPO" "$HD_FILE")" "deny"
chk "cwd ON,  heredoc fed to bash      -> deny"    "$(hook_decision "$REPO" "$HD_SHELL")" "deny"
chk "cwd ON,  GIT_DIR only in message  -> allowed" "$(hook_decision "$REPO" "cd $OFF && git commit -m \"see GIT_DIR=x\"")" "none"
chk "cwd ON,  export GIT_DIR=<OFF>     -> deny"    "$(hook_decision "$REPO" "export GIT_DIR=$OFF/.git; git commit -m x")" "deny"

printf '\n== 4c. substitutions, piped heredocs, control flow ==\n'
HD_PIPE="cat <<'EOF' | bash
git commit -m x
EOF"
HD_PIPE_CD="cd $OFF && cat <<'EOF' | sh
cd $REPO && git commit -m x
EOF"
HD_SCOPE="bash <<'EOF'
cd $OFF
EOF
git commit -m x"
HD_DATA_OFF="cd $OFF && cat <<'EOF' > notes.txt
plain notes, no commands
EOF
git commit -m x"
chk "cwd ON,  echo \$(git commit)       -> deny"    "$(hook_decision "$REPO" 'echo $(git commit -m x)')" "deny"
chk "cwd ON,  echo \`git commit\`        -> deny"    "$(hook_decision "$REPO" 'echo `git commit -m x`')" "deny"
chk "cwd ON,  \"\$(git commit)\" in DQ    -> deny"    "$(hook_decision "$REPO" 'x="$(git commit -m x)"')" "deny"
chk "cwd OFF, \$(cd <ON> && commit)     -> deny"    "$(hook_decision "$OFF" "echo \"\$(cd $REPO && git commit -m x)\"")" "deny"
chk "cwd ON,  x=\$(cd <OFF>); commit    -> deny"    "$(hook_decision "$REPO" "x=\$(cd $OFF); git commit -m x")" "deny"
chk "cwd ON,  nested \$(\$(git commit))  -> deny"    "$(hook_decision "$REPO" 'echo $(echo $(git commit -m x))')" "deny"
chk "cwd ON,  git -c k=\$(..) commit    -> deny"    "$(hook_decision "$REPO" 'git -c "user.name=$(whoami)" commit -m x')" "deny"
chk "cwd ON,  cd <OFF> && commit \$(..) -> allowed" "$(hook_decision "$REPO" "cd $OFF && git commit -m \"\$(date)\"")" "none"
chk "cwd ON,  cat <<EOF | bash         -> deny"    "$(hook_decision "$REPO" "$HD_PIPE")" "deny"
chk "cwd OFF, <<EOF | sh, cd <ON>      -> deny"    "$(hook_decision "$OFF" "$HD_PIPE_CD")" "deny"
chk "cwd ON,  bash heredoc cd is scoped -> deny"   "$(hook_decision "$REPO" "$HD_SCOPE")" "deny"
chk "cwd ON,  data heredoc, cd <OFF>   -> allowed" "$(hook_decision "$REPO" "$HD_DATA_OFF")" "none"
chk "cwd ON,  false && cd <OFF>; commit -> deny"   "$(hook_decision "$REPO" "false && cd $OFF; git commit -m x")" "deny"
chk "cwd ON,  cd <OFF> | true; commit  -> deny"    "$(hook_decision "$REPO" "cd $OFF | true; git commit -m x")" "deny"
chk "cwd ON,  cd <OFF> & commit        -> deny"    "$(hook_decision "$REPO" "cd $OFF & git commit -m x")" "deny"
chk "cwd ON,  cd <OFF> || commit       -> deny"    "$(hook_decision "$REPO" "cd $OFF || git commit -m x")" "deny"
chk "cwd ON,  cd <OFF>; git commit     -> allowed" "$(hook_decision "$REPO" "cd $OFF; git commit -m x")" "none"
chk "cwd ON,  cd <OFF> || exit; commit -> deny"    "$(hook_decision "$REPO" "cd $OFF || exit 1; git commit -m x")" "deny"

printf '\n== 5. approval + reviewed commit ==\n'
printf 'v2\n' > app.txt
"$QG/approve-commit.sh" >/dev/null 2>&1; chk "approve refuses with nothing staged" "$([ $? -ne 0 ] && echo yes || echo no)" "yes"
git add app.txt
"$QG/approve-commit.sh" | sed 's/^/        /'
APPROVAL=$("$QG/quality-gate-state.sh" approval-path)
[ -f "$APPROVAL" ] && ok "approval marker created" || bad "approval marker missing"
case "$APPROVAL" in *.git/*) ok "approval marker inside the Git dir";; *) bad "approval marker outside the Git dir";; esac
chk "approval invisible to git status" "$(git status --porcelain | grep -c 'quality-gate' || true)" "0"
grep -q '^head=' "$APPROVAL" && ok "approval records HEAD" || bad "approval missing head="
grep -q '^diff_sha256=' "$APPROVAL" && ok "approval records staged diff sha256" || bad "approval missing diff_sha256="
grep -q '^approved_at=' "$APPROVAL" && ok "approval records timestamp" || bad "approval missing approved_at="

printf '\n== 6. tamper detection ==\n'
printf 'v3-tampered\n' > app.txt; git add app.txt
OUT=$("$QG/commit-reviewed.sh" -m "should be refused" 2>&1); RC=$?
chk "staged-diff drift refused"        "$([ $RC -ne 0 ] && echo yes || echo no)" "yes"
printf '%s' "$OUT" | grep -q 'staged diff changed after Codex approval' && ok "correct drift message" || bad "wrong drift message: $OUT"
[ ! -f "$APPROVAL" ] && ok "stale approval invalidated on drift" || bad "stale approval survived drift"

printf '\n== 7. happy-path reviewed commit ==\n'
"$QG/approve-commit.sh" >/dev/null
OUT=$("$QG/commit-reviewed.sh" -m "feat: bump app to v3" 2>&1); RC=$?
chk "reviewed commit succeeds"          "$RC" "0"
printf '%s' "$OUT" | sed 's/^/        /'
chk "commit landed"                     "$(git log --oneline | wc -l | tr -d ' ')" "2"
chk "commit message correct"            "$(git log -1 --pretty=%s)" "feat: bump app to v3"
[ ! -f "$APPROVAL" ] && ok "approval consumed after commit" || bad "approval not consumed"

printf '\n== 8. reuse / HEAD-drift protection ==\n'
printf 'v4\n' > app.txt; git add app.txt
OUT=$("$QG/commit-reviewed.sh" -m "no approval" 2>&1); RC=$?
chk "commit without approval refused"   "$([ $RC -ne 0 ] && echo yes || echo no)" "yes"
printf '%s' "$OUT" | grep -q 'No Quality Gate approval found' && ok "correct no-approval message" || bad "wrong message: $OUT"
"$QG/approve-commit.sh" >/dev/null
git commit -qm "sneaky out-of-band commit"    # simulate HEAD moving underneath
printf 'v5\n' > app.txt; git add app.txt
OUT=$("$QG/commit-reviewed.sh" -m "stale head" 2>&1); RC=$?
chk "HEAD drift refused"                "$([ $RC -ne 0 ] && echo yes || echo no)" "yes"
printf '%s' "$OUT" | grep -q 'HEAD changed after Codex approval' && ok "correct HEAD-drift message" || bad "wrong message: $OUT"

printf '\n== 9. clear-approval keeps the gate ON ==\n'
"$QG/approve-commit.sh" >/dev/null
"$QG/clear-approval.sh" | sed 's/^/        /'
[ ! -f "$APPROVAL" ] && ok "approval cleared" || bad "approval not cleared"
"$QG/quality-gate-state.sh" enabled && ok "gate still ON after clear-approval" || bad "clear-approval disabled the gate"
"$QG/clear-approval.sh" >/dev/null 2>&1; chk "clear-approval idempotent" "$?" "0"

printf '\n== 9b. documentation-only commit (no review) ==\n'
git commit -qm "flush the staged app.txt"      # start from a clean index
# docs_try <message> -> sets OUT / RC
docs_try() { OUT=$("$QG/commit-reviewed.sh" --docs-only -m "$1" 2>&1); RC=$?; }
# docs_refused <label> <path that must be listed>: expects a refusal, no commit
docs_refused() {
  local before; before=$(git rev-list --count HEAD)
  docs_try "docs: must be refused"
  chk "$1 -> refused" "$RC" "1"
  printf '%s' "$OUT" | grep -q -- "^  $2\$" && ok "$1 -> lists $2" || bad "$1 -> $2 not listed: $OUT"
  chk "$1 -> nothing committed" "$(git rev-list --count HEAD)" "$before"
}
# back to a clean index and working tree (throwaway repo only)
docs_reset() { git reset -q; rm -rf README.md docs skills .github CLAUDE.md AGENTS.override.md link.md run.md app.md; git checkout -q -- .; }

docs_try "docs: nothing staged"
chk "docs-only: nothing staged -> refused" "$RC" "1"

mkdir -p docs
printf '# Readme\n' > README.md; printf 'guide\n' > "docs/My Guide.MD"; printf 'ref\n' > docs/ref.rst
git add README.md docs
BEFORE=$(git rev-list --count HEAD)
docs_try "docs: add the readme and guides"
chk "docs-only: docs staged, no approval -> committed" "$RC" "0"
printf '%s' "$OUT" | grep -q 'Codex review: skipped' && ok "docs-only: output says the review was skipped" || bad "docs-only: wrong output: $OUT"
chk "docs-only: exactly one commit landed" "$(git rev-list --count HEAD)" "$((BEFORE + 1))"
chk "docs-only: commit message correct" "$(git log -1 --pretty=%s)" "docs: add the readme and guides"
chk "docs-only: index clean afterwards" "$(git diff --cached --name-only | wc -l | tr -d ' ')" "0"

printf '# Readme v2\n' > README.md; git rm -q docs/ref.rst; git add README.md
docs_try "docs: edit one, delete one"
chk "docs-only: edit + deletion of docs -> committed" "$RC" "0"

printf '# Readme v3\n' > README.md; printf 'v7\n' > app.txt; git add README.md app.txt
docs_refused "docs-only: docs + code" "app.txt"
chk "docs-only: refusal keeps the files staged" "$(git diff --cached --name-only | wc -l | tr -d ' ')" "2"
docs_reset

git mv app.txt app.md
docs_refused "docs-only: code renamed to .md" "app.txt"
git mv app.md app.txt; docs_reset

printf 'x\n' > CLAUDE.md; git add CLAUDE.md
docs_refused "docs-only: CLAUDE.md" "CLAUDE.md"
docs_reset
printf 'x\n' > AGENTS.override.md; git add AGENTS.override.md
docs_refused "docs-only: AGENTS.override.md" "AGENTS.override.md"
docs_reset
mkdir -p skills/demo; printf 'x\n' > skills/demo/SKILL.md; git add skills
docs_refused "docs-only: SKILL.md" "skills/demo/SKILL.md"
docs_reset
mkdir -p .github; printf 'x\n' > .github/copilot-instructions.md; git add .github
docs_refused "docs-only: .md in a dot-directory" ".github/copilot-instructions.md"
docs_reset
printf 'x\n' > run.md; chmod +x run.md; git add run.md
docs_refused "docs-only: executable .md" "run.md"
docs_reset
ln -s app.txt link.md; git add link.md
docs_refused "docs-only: symlink named .md" "link.md"
docs_reset

# The check must see the whole index, also from a subdirectory with
# diff.relative set (regression: `git diff` then hides paths outside of it).
git config diff.relative true
printf 'guide v2\n' > "docs/My Guide.MD"; printf 'v7\n' > app.txt; git add "docs/My Guide.MD" app.txt
cd docs || exit 1
docs_refused "docs-only: diff.relative, run from a subdirectory" "app.txt"
cd "$REPO" || exit 1
git config --unset diff.relative
docs_reset

# A pending approval: untouched by a refusal, cleared once a docs commit moves HEAD.
printf 'v7\n' > app.txt; git add app.txt
"$QG/approve-commit.sh" >/dev/null
docs_try "docs: must be refused"
[ -f "$APPROVAL" ] && ok "docs-only: refusal leaves a pending approval alone" || bad "docs-only: refusal removed the approval"
git reset -q; git checkout -q -- .
printf '# Readme v4\n' > README.md; git add README.md
docs_try "docs: readme v4"
chk "docs-only: commits while an approval is pending" "$RC" "0"
[ ! -f "$APPROVAL" ] && ok "docs-only: stale approval cleared after the commit" || bad "docs-only: stale approval survived"

# First commit of a repository (no HEAD yet).
NEWREPO="$TMPROOT/newrepo"; mkdir -p "$NEWREPO"
( cd "$NEWREPO" && git init -q -b main . && git config user.email qg@test.local && git config user.name "QG Test" \
  && "$QG/quality-gate-state.sh" enable >/dev/null && printf '# New\n' > README.md && git add README.md \
  && "$QG/commit-reviewed.sh" --docs-only -m "docs: first commit" >/dev/null 2>&1 )
chk "docs-only: works as the first commit of a repository" "$?" "0"
OUT=$(cd "$OFF" && "$QG/commit-reviewed.sh" --docs-only -m "docs: x" 2>&1); RC=$?
chk "docs-only: gate OFF -> precondition failure" "$RC" "2"

printf '\n== 9c. the reviewed path covers the whole index ==\n'
# `git diff` honours diff.relative: from a subdirectory it hides every staged
# path outside of it (regression: the approval hash did not cover those paths).
git config diff.relative true
printf 'guide v3\n' > "docs/My Guide.MD"; git add "docs/My Guide.MD"
cd docs || exit 1
"$QG/approve-commit.sh" >/dev/null
printf 'v8\n' > ../app.txt; git add ../app.txt        # staged after the approval
OUT=$("$QG/commit-reviewed.sh" -m "must be refused" 2>&1); RC=$?
cd "$REPO" || exit 1
chk "diff.relative: file staged outside the directory after approval -> refused" "$RC" "1"
printf '%s' "$OUT" | grep -q 'staged diff changed after Codex approval' && ok "diff.relative: correct drift message" || bad "diff.relative: wrong message: $OUT"
git restore --staged "docs/My Guide.MD"; git checkout -q -- "docs/My Guide.MD"
OUT=$(cd docs && "$QG/approve-commit.sh" 2>&1); RC=$?
chk "diff.relative: approval from a subdirectory sees a file staged outside of it" "$RC" "0"
printf '%s' "$OUT" | grep -q '^    app.txt$' && ok "diff.relative: approval lists that file" || bad "diff.relative: file not listed: $OUT"
OUT=$(cd docs && "$QG/commit-reviewed.sh" -m "feat: bump app to v8" 2>&1); RC=$?
chk "diff.relative: reviewed commit from a subdirectory succeeds" "$RC" "0"
git config --unset diff.relative

# diff.external replaces the patch with whatever a program prints; `true` prints
# nothing (regression: every staged diff then had the same hash).
git config diff.external true
printf 'v9\n' > app.txt; git add app.txt
"$QG/approve-commit.sh" >/dev/null
printf 'v10\n' > app.txt; git add app.txt
OUT=$("$QG/commit-reviewed.sh" -m "must be refused" 2>&1); RC=$?
chk "diff.external: change staged after approval -> refused" "$RC" "1"
git config --unset diff.external
git reset -q; git checkout -q -- .

printf '\n== 10. git worktree ==\n'
git worktree add -q "$TMPROOT/wt" -b wtbranch >/dev/null 2>&1
if [ -d "$TMPROOT/wt" ]; then
  WT_MARKER=$(cd "$TMPROOT/wt" && "$QG/quality-gate-state.sh" marker-path)
  [ "$WT_MARKER" != "$MARKER" ] && ok "worktree gets its own marker path" || bad "worktree shares the main marker path"
  case "$WT_MARKER" in *worktrees*) ok "worktree marker under .git/worktrees/";; *) bad "unexpected worktree marker: $WT_MARKER";; esac
  (cd "$TMPROOT/wt" && "$QG/quality-gate-state.sh" enabled) 2>/dev/null
  chk "worktree defaults to OFF (independent)" "$([ $? -ne 0 ] && echo yes || echo no)" "yes"
  chk "hook in OFF worktree -> allowed" "$(hook_decision "$TMPROOT/wt" 'git commit -m x')" "none"
  (cd "$TMPROOT/wt" && "$QG/quality-gate-state.sh" enable >/dev/null)
  chk "hook in ON worktree  -> deny"    "$(hook_decision "$TMPROOT/wt" 'git commit -m x')" "deny"
  chk "worktree marker invisible to git status" "$(cd "$TMPROOT/wt" && git status --porcelain | grep -c quality-gate || true)" "0"
else
  bad "could not create worktree"
fi

printf '\n== 11. disable ==\n'
chk "disable reports previous state"    "$("$QG/quality-gate-state.sh" disable)" "was-enabled"
"$QG/quality-gate-state.sh" enabled 2>/dev/null; chk "gate OFF after disable" "$([ $? -ne 0 ] && echo yes || echo no)" "yes"
chk "disable is idempotent"             "$("$QG/quality-gate-state.sh" disable)" "disabled"
chk "hook: OFF again -> git commit allowed" "$(hook_decision "$REPO" 'git commit -m x')" "none"
printf 'v6\n' > app.txt; git add app.txt; git commit -qm "normal commit after disable"
chk "normal git commit works after disable" "$?" "0"
[ ! -f "$MARKER" ] && ok "enable marker removed" || bad "enable marker survived disable"
chk "no quality-gate leftovers in working tree" "$(git status --porcelain | grep -c quality-gate || true)" "0"

printf '\n== 12. outside a Git repository ==\n'
OUT=$(cd "$TMPROOT" && "$QG/quality-gate-state.sh" status 2>&1); RC=$?
chk "status errors outside a repo"      "$([ $RC -ne 0 ] && echo yes || echo no)" "yes"
printf '%s' "$OUT" | grep -q 'Not inside a Git repository' && ok "clear out-of-repo error" || bad "unclear error: $OUT"

printf '\n== 13. cmux / codex availability ==\n'
"$QG/cmux-status.sh" available && ok "cmux: available" || printf '  INFO  cmux: unavailable (Quality Gate still works)\n'
command -v codex >/dev/null 2>&1 && ok "codex CLI: available ($(codex --version 2>/dev/null))" || bad "codex CLI: unavailable"
# Exercise the no-op path with cmux removed from PATH, so the live sidebar is untouched.
( PATH="/usr/bin:/bin"; "$QG/cmux-status.sh" phase Testing >/dev/null 2>&1 ); chk "cmux-status.sh no-ops without cmux" "$?" "0"
( PATH="/usr/bin:/bin"; "$QG/cmux-status.sh" notify-passed "x" >/dev/null 2>&1 ); chk "notify-passed no-ops without cmux" "$?" "0"

printf '\n== 14. codex invocation, all modes (stubbed CLI: no network, no tokens) ==\n'
STUB_DIR="$TMPROOT/stub"; mkdir -p "$STUB_DIR"
install_stub_json() {
cat > "$STUB_DIR/codex" <<'STUB'
#!/bin/bash
# Fake Codex CLI. Logs argv, emits a `--json` style event stream on stdout,
# honours -o, and exits with $QG_STUB_EXIT. `mcp list --json` reports one
# enabled and one already-disabled server and is not logged.
if [ "$*" = "mcp list --json" ]; then
  printf '[{"name":"stub-mcp","enabled":true},{"name":"off-mcp","enabled":false}]\n'
  exit 0
fi
printf '%s\n' "$*" >> "$QG_STUB_LOG"
out=""; prev=""
for a in "$@"; do
  if [ "$prev" = "-o" ]; then out="$a"; fi
  prev="$a"
done
printf '{"type":"thread.started","thread_id":"t"}\n'
printf '{"type":"turn.started"}\n'
printf '{"type":"item.started","item":{"type":"command_execution","command":"/bin/zsh -lc \\"git status --short && git diff\\"","status":"in_progress"}}\n'
printf '{"type":"item.completed","item":{"type":"command_execution","command":"/bin/zsh -lc \\"git status --short && git diff\\"","status":"completed"}}\n'
if [ "${QG_STUB_NO_AGENT_MSG:-0}" != "1" ]; then
  printf '{"type":"item.completed","item":{"type":"agent_message","text":"Stubbed review: no blocking issues found."}}\n'
fi
if [ "${QG_STUB_ERROR_EVENT:-0}" = "1" ]; then
  printf '{"type":"error","message":"The stub model is not supported."}\n'
  printf '{"type":"turn.failed","error":{"message":"The stub model is not supported."}}\n'
  exit 1
fi
printf '{"type":"turn.completed"}\n'
if [ -n "$out" ] && [ "${QG_STUB_EMPTY:-0}" != "1" ]; then
  printf 'Stubbed review: no blocking issues found.\n' > "$out"
fi
exit "${QG_STUB_EXIT:-0}"
STUB
chmod +x "$STUB_DIR/codex"
}
install_stub_json
export QG_STUB_LOG="$TMPROOT/stub.log"

SREPO="$TMPROOT/stubrepo"; mkdir -p "$SREPO"; cd "$SREPO" || exit 1
git init -q -b main .; git config user.email qg@test.local; git config user.name "QG Test"
printf 'v1\n' > s.txt; git add s.txt; git commit -qm init
printf 'v2\n' > s.txt
"$QG/quality-gate-state.sh" enable >/dev/null

# stub_run <mode> -> prints "<exit> <status>"; stderr kept in $TMPROOT/stub.err
stub_run() {
  : > "$QG_STUB_LOG"
  local out
  out=$(PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" "$1" --pass t 2>"$TMPROOT/stub.err")
  local rc=$?
  printf '%s %s\n' "$rc" "$(printf '%s' "$out" | sed -n 's/^QG_CODEX_STATUS=//p')"
}

# This is the regression guard for the bash 3.2 empty-array bug: full mode built
# an empty QUICKCFG array and died on "${QUICKCFG[@]}" before reaching codex.
R=$(stub_run --full)
chk "full: exit + status"              "$R" "0 ok"
grep -q 'unbound variable' "$TMPROOT/stub.err" && bad "full: 'unbound variable' in stderr (bash 3.2 empty-array bug)" \
                                               || ok "full: no 'unbound variable' (bash 3.2 empty-array guard)"
grep -q '^exec -s read-only ' "$QG_STUB_LOG"           && ok "full: read-only sandbox passed"   || bad "full: sandbox flag missing"
grep -q 'approval_policy="never"' "$QG_STUB_LOG"       && ok "full: approval_policy=never"      || bad "full: approval flag missing"
grep -q 'model_reasoning_effort="high"' "$QG_STUB_LOG" && ok "full: forces reasoning effort high" || bad "full: effort not high"
grep -q -- ' -m gpt-6.3-astra' "$QG_STUB_LOG"          && ok "full: pins model gpt-6.3-astra"        || bad "full: model not gpt-6.3-astra"
grep -q 'mcp_servers' "$QG_STUB_LOG"                   && bad "full: must NOT disable MCP servers" || ok "full: keeps MCP servers"
grep -q -- '--disable plugins' "$QG_STUB_LOG"          && bad "full: must NOT disable plugins"     || ok "full: keeps plugins"
grep -q ' review --uncommitted ' "$QG_STUB_LOG"        && ok "full: reviews uncommitted changes" || bad "full: wrong codex subcommand"

R=$(stub_run --quick)
chk "quick: exit + status"             "$R" "0 ok"
grep -q 'unbound variable' "$TMPROOT/stub.err" && bad "quick: 'unbound variable' in stderr" \
                                               || ok "quick: no 'unbound variable'"
grep -q 'model_reasoning_effort="low"' "$QG_STUB_LOG"  && ok "quick: forces reasoning effort low" || bad "quick: effort not lowered"
grep -q -- ' -m gpt-6.3-astra' "$QG_STUB_LOG"          && ok "quick: pins model gpt-6.3-astra"       || bad "quick: model not gpt-6.3-astra"
grep -q 'mcp_servers.stub-mcp.enabled=false' "$QG_STUB_LOG" && ok "quick: disables each MCP server by name" || bad "quick: MCP not disabled"
grep -q 'mcp_servers.off-mcp' "$QG_STUB_LOG"           && bad "quick: touched an already-disabled MCP server" || ok "quick: leaves disabled MCP servers alone"
grep -q 'mcp_servers={}' "$QG_STUB_LOG"                && bad "quick: mcp_servers={} removes nothing" || ok "quick: no ineffective mcp_servers={}"
grep -q -- '--disable plugins' "$QG_STUB_LOG"          && ok "quick: disables plugins"            || bad "quick: plugins not disabled"
grep -q '^exec -s read-only ' "$QG_STUB_LOG"           && ok "quick: keeps read-only sandbox"     || bad "quick: sandbox flag missing"

R=$(stub_run --standard)
chk "standard: exit + status"          "$R" "0 ok"
grep -q 'unbound variable' "$TMPROOT/stub.err" && bad "standard: 'unbound variable' in stderr" \
                                               || ok "standard: no 'unbound variable'"
grep -q 'model_reasoning_effort="medium"' "$QG_STUB_LOG" && ok "standard: forces reasoning effort medium" || bad "standard: effort not medium"
grep -q -- ' -m gpt-6.3-astra' "$QG_STUB_LOG"          && ok "standard: pins model gpt-6.3-astra"    || bad "standard: model not gpt-6.3-astra"
grep -q 'mcp_servers.stub-mcp.enabled=false' "$QG_STUB_LOG" && ok "standard: disables each MCP server by name" || bad "standard: MCP not disabled"
grep -q -- '--disable plugins' "$QG_STUB_LOG"          && ok "standard: disables plugins"         || bad "standard: plugins not disabled"
grep -q '^exec -s read-only ' "$QG_STUB_LOG"           && ok "standard: keeps read-only sandbox"  || bad "standard: sandbox flag missing"
grep -q 'approval_policy="never"' "$QG_STUB_LOG"       && ok "standard: approval_policy=never"    || bad "standard: approval flag missing"
R=$(: > "$QG_STUB_LOG"; out=$(PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" --standard --pass t --skip-unchanged 2>/dev/null); printf '%s %s\n' "$?" "$(printf '%s' "$out" | sed -n 's/^QG_CODEX_STATUS=//p')")
chk "standard: --skip-unchanged reuses the review" "$R" "0 unchanged"
R=$(PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" --mode bogus --pass t 2>/dev/null; echo $?)
chk "unknown mode is rejected"          "$R" "1"

FP="$(cd "$SREPO" && "$QG/quality-gate-state.sh" marker-path | sed 's/quality-gate-enabled/quality-gate-review-latest.md.fingerprint/')"
[ -f "$FP" ] && ok "fingerprint recorded after a successful review" || bad "fingerprint not recorded"
R=$(: > "$QG_STUB_LOG"; out=$(PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" --quick --pass t --skip-unchanged 2>/dev/null); printf '%s %s\n' "$?" "$(printf '%s' "$out" | sed -n 's/^QG_CODEX_STATUS=//p')")
chk "--skip-unchanged reuses the review" "$R" "0 unchanged"
[ ! -s "$QG_STUB_LOG" ] && ok "--skip-unchanged did not invoke codex at all" || bad "codex was invoked despite unchanged content"

# The review runs from the top level: the same fingerprint from a subdirectory,
# and an untracked file outside of it still invalidates the reuse.
mkdir -p "$SREPO/sub"
# skip_from_sub -> status of a --skip-unchanged review started in sub/
skip_from_sub() {
  : > "$QG_STUB_LOG"
  ( cd "$SREPO/sub" && PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" --quick --pass t --skip-unchanged 2>/dev/null ) \
    | sed -n 's/^QG_CODEX_STATUS=//p'
}
chk "fingerprint is the same from a subdirectory" "$(skip_from_sub)" "unchanged"
printf 'new\n' > "$SREPO/outside.txt"
chk "untracked file outside the subdirectory forces a fresh review" "$(skip_from_sub)" "ok"
[ -s "$QG_STUB_LOG" ] && ok "codex was invoked for the changed content" || bad "codex was not invoked for changed content"

# The fingerprint describes the working tree, a commit takes the index.
# skip_review -> status of a --skip-unchanged review in the current directory
skip_review() {
  : > "$QG_STUB_LOG"
  PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" --quick --pass t --skip-unchanged 2>/dev/null \
    | sed -n 's/^QG_CODEX_STATUS=//p'
}
git add s.txt
chk "staging a reviewed file as it is keeps the review" "$(skip_review)" "unchanged"
# regression: other content staged, then the reviewed content put back
printf 'unreviewed\n' > s.txt; git add s.txt; printf 'v2\n' > s.txt
chk "staged content that differs from the working tree forces a fresh review" "$(skip_review)" "ok"
chk "that state, once reviewed, is reused" "$(skip_review)" "unchanged"

# regression: before the first commit there is no HEAD to compare against
FREPO="$TMPROOT/firstrepo"; mkdir -p "$FREPO"
R=$( cd "$FREPO" && git init -q -b main . && "$QG/quality-gate-state.sh" enable >/dev/null \
     && printf 'one\n' > a.txt && git add a.txt && skip_review >/dev/null \
     && printf 'two\n' > a.txt && git add a.txt && skip_review )
chk "first commit: changed staged content forces a fresh review" "$R" "ok"

# model overrides: QG_MODEL_<MODE> replaces the default; empty string unpins.
: > "$QG_STUB_LOG"
out=$(PATH="$STUB_DIR:$PATH" QG_MODEL_FULL="gpt-6.1-sol" "$QG/codex-review.sh" --full --pass t 2>/dev/null)
grep -q -- ' -m gpt-6.1-sol' "$QG_STUB_LOG"            && ok "full: QG_MODEL_FULL overrides the model" || bad "full: QG_MODEL_FULL ignored"
chk "full: trailer reports overridden model" "$(printf '%s' "$out" | sed -n 's/^QG_CODEX_MODEL=//p')" "gpt-6.1-sol"
: > "$QG_STUB_LOG"
out=$(PATH="$STUB_DIR:$PATH" QG_MODEL_QUICK="" "$QG/codex-review.sh" --quick --pass t 2>/dev/null)
grep -q -- ' -m ' "$QG_STUB_LOG"                       && bad "quick: empty QG_MODEL_QUICK must not pin a model" || ok "quick: empty QG_MODEL_QUICK leaves model to config"
chk "quick: trailer reports config model" "$(printf '%s' "$out" | sed -n 's/^QG_CODEX_MODEL=//p')" "config"
: > "$QG_STUB_LOG"
out=$(PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" --standard --pass t 2>/dev/null)
chk "standard: trailer reports model"   "$(printf '%s' "$out" | sed -n 's/^QG_CODEX_MODEL=//p')" "gpt-6.3-astra"
grep -q '^Model: gpt-6.3-astra (reasoning effort medium)$' "$(printf '%s' "$out" | sed -n 's/^QG_CODEX_REVIEW_FILE=//p')" \
  && ok "standard: review header names model and effort" || bad "standard: review header missing model line"

# timeout defaults: full 2400s, standard 900s, quick 300s, --timeout wins over all
stub_timeout() {
  : > "$QG_STUB_LOG"
  PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" "$@" --pass t 2>/dev/null \
    | sed -n 's/^QG_CODEX_TIMEOUT=//p'
}
chk "full default timeout"             "$(stub_timeout --full)" "2400"
chk "quick default timeout"            "$(stub_timeout --quick)" "300"
chk "standard default timeout"         "$(stub_timeout --standard)" "900"
chk "--timeout overrides full default" "$(stub_timeout --full --timeout 77)" "77"

R=$(QG_STUB_EMPTY=1 QG_STUB_NO_AGENT_MSG=1 stub_run --full)
chk "empty codex output is not a pass"  "$R" "4 empty"
R=$(QG_STUB_EXIT=3 stub_run --full)
chk "codex non-zero exit is not a pass" "$R" "5 error"

# With --json the reason for a failure is an event on stdout, not stderr.
R=$(QG_STUB_ERROR_EVENT=1 stub_run --full)
chk "codex error event is not a pass"   "$R" "5 error"
grep -q -- '--- codex error ---' "$TMPROOT/stub.err"  && ok "failure shows the codex error section" || bad "codex error section missing"
chk "failure reason shown once"         "$(grep -c 'The stub model is not supported.' "$TMPROOT/stub.err")" "1"

# A CLI that rejects the arguments is a failed review. It must not be retried
# with fewer arguments: that would drop the read-only sandbox.
cat > "$STUB_DIR/codex" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$QG_STUB_LOG"
case "$*" in
  *"-s read-only"*) printf "error: unexpected argument '-s' found\n" >&2; exit 2 ;;
esac
out=""; prev=""
for a in "$@"; do if [ "$prev" = "-o" ]; then out="$a"; fi; prev="$a"; done
[ -n "$out" ] && printf 'Stubbed review without a sandbox.\n' > "$out"
exit 0
STUB
chmod +x "$STUB_DIR/codex"
R=$(stub_run --full)
chk "rejected arguments fail the review" "$R" "5 error"
chk "rejected arguments are not retried" "$(wc -l < "$QG_STUB_LOG" | tr -d ' ')" "1"
grep -q "unexpected argument" "$TMPROOT/stub.err" && ok "rejection reason shown from stderr" || bad "rejection reason missing"


printf '\n== 15. live progress during a Codex review ==\n'
install_stub_json
: > "$QG_STUB_LOG"
PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" --full --pass t >/dev/null 2>&1
grep -q -- '--json' "$QG_STUB_LOG" && ok "codex is asked for a --json event stream" \
                                  || bad "--json not passed; live progress impossible"

RF=$(cd "$SREPO" && "$QG/quality-gate-state.sh" marker-path | sed 's/quality-gate-enabled/quality-gate-review-latest.md/')
: > "$QG_STUB_LOG"
PATH="$STUB_DIR:$PATH" "$QG/codex-review.sh" --full --pass t >/dev/null 2>&1
grep -q 'Codex inspected the repository with:' "$RF" \
  && ok "review artifact records what Codex inspected" || bad "activity trace missing from artifact"
grep -q 'git status --short' "$RF" && ok "trace shows the actual commands" || bad "trace has no commands"

# With no -o output the review must come from the event stream as prose,
# never as raw JSON.
R=$(QG_STUB_EMPTY=1 stub_run --full)
chk "review recovered from the event stream" "$R" "0 ok"
grep -q '"type":' "$RF" && bad "raw JSON leaked into the review artifact" \
                        || ok "artifact holds prose, not raw JSON"
grep -q 'Stubbed review' "$RF" && ok "agent_message became the review body" || bad "agent_message not extracted"

# The pill helpers must never break a run, with or without cmux.
( PATH="/usr/bin:/bin"; "$QG/cmux-status.sh" codex "1:23" "cat x.js" >/dev/null 2>&1 ); chk "codex pill no-ops without cmux" "$?" "0"
( PATH="/usr/bin:/bin"; "$QG/cmux-status.sh" codex-clear >/dev/null 2>&1 ); chk "codex-clear no-ops without cmux" "$?" "0"
"$QG/cmux-status.sh" codex-clear >/dev/null 2>&1; chk "codex-clear is safe to call anytime" "$?" "0"

# A quote in the command text must not corrupt the pill value (regression).
ACT=$(STDOUT_FILE="$TMPROOT/act.jsonl"
      printf '{"type":"item.started","item":{"type":"command_execution","command":"%s"}}\n' "'" > "$TMPROOT/act.jsonl"
      eval "$(sed -n '/^qg_codex_activity() {/,/^}/p' "$QG/codex-review.sh")"; qg_codex_activity)
chk "lone quote falls back instead of corrupting the pill" "$ACT" "starting"
ACT=$(STDOUT_FILE="$TMPROOT/act.jsonl"
      printf '{"type":"item.started","item":{"type":"command_execution","command":"/bin/zsh -lc \\"git status --short && git diff\\""}}\n' > "$TMPROOT/act.jsonl"
      eval "$(sed -n '/^qg_codex_activity() {/,/^}/p' "$QG/codex-review.sh")"; qg_codex_activity)
chk "escaped-quote command renders readably" "$ACT" "git status --short git diff"

"$QG/quality-gate-state.sh" disable >/dev/null
cd "$REPO" 2>/dev/null || cd "$TMPROOT" || exit 1

printf '\n== cleanup ==\n'
cd / || exit
rm -rf "$TMPROOT"
[ ! -d "$TMPROOT" ] && ok "temp repo removed" || bad "temp repo left behind: $TMPROOT"

printf '\n==================================\n'
printf 'PASS: %s   FAIL: %s\n' "$PASS" "$FAIL"
printf '==================================\n'
[ "$FAIL" -eq 0 ]
