#!/usr/bin/env bash
# Automated checks for claude-sandbox. Needs the base image (run install.sh).
# Works in a temporary folder; touches nothing else on the host.
# Single-quoted $(...) and ~ are meant to expand inside the container, not here.
# shellcheck disable=SC2016,SC2088
set -uo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SB="$repo_dir/claude-sandbox"
user_lc=$(echo "$USER" | tr '[:upper:]' '[:lower:]')

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
proj="$tmp/proj"          # project with a config file
bare="$tmp/bare"          # project without a config file
mkdir -p "$proj/sub" "$proj/.claude" "$bare" "$tmp/sibling" "$tmp/data"
git -C "$proj" init -q
touch "$proj/.claude-sandbox" "$proj/.mcp.json" "$proj/.claude/settings.json"

passed=0
failed=0
check() {  # check NAME COMMAND...  (passes if COMMAND exits 0)
    local name="$1"; shift
    if out=$("$@" 2>&1); then
        echo "PASS  $name"; passed=$((passed + 1))
    else
        echo "FAIL  $name"; echo "$out" | sed 's/^/      /'; failed=$((failed + 1))
    fi
}
# sb DIR 'bash commands': run commands in the sandbox started from DIR.
sb() { (cd "$1" && "$SB" --shell -c "$2" < /dev/null); }
# fails CMD...: passes if CMD fails.
fails() { ! "$@"; }

echo "== 1. identity and visibility"
check "uid matches host" sb "$proj" "[ \$(id -u) = $(id -u) ]"
check "parent folder shows only the project" sb "$proj" "[ \"\$(ls -A $tmp)\" = proj ]"
check "home shows only mounted paths" sb "$proj" '
    for f in $(ls -A ~); do
        case $f in .claude|.claude.json|.gitconfig|.config|.cache|.local|.npm|.bashrc|.bash_logout|.profile) ;;
        *) echo "unexpected: $f"; exit 1 ;; esac
    done'
check "claude is the host version" sb "$proj" "[ \"\$(claude --version)\" = \"$("$HOME/.local/bin/claude" --version)\" ]"

echo "== 2. read-only and writable paths"
# Every ~/.claude entry outside the allowlist must be read-only.
check "~/.claude entries are read-only, except the allowlist" sb "$proj" '
    allow=" projects todos plans file-history session-env shell-snapshots paste-cache history.jsonl .credentials.json "
    for f in ~/.claude/* ~/.claude/.[!.]*; do
        [ -e "$f" ] || continue
        case "$allow" in *" $(basename "$f") "*) continue ;; esac
        if [ -w "$f" ]; then echo "writable: $f"; exit 1; fi
    done
    ! touch ~/.claude/new-file 2>/dev/null'
for p in .git/config .git/hooks/x .mcp.json .claude/settings.json .claude-sandbox; do
    check "write fails: $p" sb "$proj" "! touch $proj/$p 2>/dev/null"
done
check "write works: .claude-sandbox.Dockerfile" sb "$proj" \
    "touch $proj/.claude-sandbox.Dockerfile && rm $proj/.claude-sandbox.Dockerfile"
check "write works: ~/.claude/projects" sb "$proj" \
    "f=~/.claude/projects/.sandbox-test-\$\$ && touch \$f && rm \$f"

check "project is marked as trusted" sb "$proj" \
    "jq -e --arg p $proj '.projects[\$p].hasTrustDialogAccepted == true' ~/.claude.json"

echo "== 3. scratch mode (no config file)"
check "/workspace is not marked as trusted" sb "$bare" \
    "jq -e '.projects[\"/workspace\"].hasTrustDialogAccepted != true' ~/.claude.json"
check "cwd is /workspace" sb "$bare" '[ "$(pwd)" = /workspace ]'
check "project is not visible" sb "$bare" "[ ! -e $bare ]"
sb "$bare" 'touch /workspace/leftover' >/dev/null 2>&1
check "/workspace is empty in the next session" sb "$bare" '[ ! -e /workspace/leftover ]'

echo "== 4. subfolder"
check "git root mounted, cwd is the subfolder" sb "$proj/sub" \
    "[ \"\$(pwd)\" = $proj/sub ] && [ -e $proj/.claude-sandbox ]"

echo "== 5. refuses in \$HOME"
check "refuses to run in \$HOME" fails sb "$HOME" true

echo "== 6. sudo"
check "sudo works by default" sb "$proj" 'sudo true'
echo "sudo no" > "$proj/.claude-sandbox"
check "sudo fails with 'sudo no'" sb "$proj" '! sudo true 2>/dev/null'

echo "== 7. GPUs and shared memory"
if command -v nvidia-smi >/dev/null; then
    echo "gpus 0" > "$proj/.claude-sandbox"
    check "'gpus 0' shows one GPU" sb "$proj" '[ $(nvidia-smi -L | wc -l) = 1 ]'
else
    echo "SKIP  no nvidia-smi on the host"
fi
: > "$proj/.claude-sandbox"
check "/dev/shm is 16G" sb "$proj" '[ "$(df -h --output=size /dev/shm | tail -1 | tr -d " ")" = 16G ]'

echo "== 8. config errors and extra mounts"
echo "mount $tmp/data:/data:ro" > "$proj/.claude-sandbox"
check "ro mount is visible but not writable" sb "$proj" '[ -d /data ] && ! touch /data/x 2>/dev/null'
echo "mount $tmp/missing:/data" > "$proj/.claude-sandbox"
check "missing mount source is an error" fails sb "$proj" true
echo "colour blue" > "$proj/.claude-sandbox"
check "unknown key is an error" fails sb "$proj" true
: > "$proj/.claude-sandbox"

echo "== 9. project Dockerfile"
printf 'FROM claude-sandbox-%s\nRUN sudo apt-get update && sudo apt-get install -y --no-install-recommends tree\n' \
    "$user_lc" > "$proj/.claude-sandbox.Dockerfile"
check "installed package is available" sb "$proj" 'command -v tree'
start=$(date +%s)
sb "$proj" true >/dev/null 2>&1
check "second launch takes under 5 s ($(( $(date +%s) - start )) s)" [ $(( $(date +%s) - start )) -lt 5 ]
hash=$(printf '%s' "$proj" | sha256sum | cut -c1-8)
docker image rm "claude-sandbox-$user_lc-proj-$hash" >/dev/null
rm "$proj/.claude-sandbox.Dockerfile"

echo "== 10. docker socket"
echo "docker-socket yes" > "$proj/.claude-sandbox"
check "docker ps works" sb "$proj" 'docker ps'
check "warning is printed" bash -c "cd $proj && $SB --shell -c true 2>&1 < /dev/null | grep -q WARNING"
: > "$proj/.claude-sandbox"

echo "== 11. --scratch flag"
# A Dockerfile that cannot build: the checks below fail if --scratch builds it.
echo "FROM no-such-image" > "$proj/.claude-sandbox.Dockerfile"
check "ignores the project, its config and its Dockerfile" bash -c \
    "cd $proj && $SB --scratch --shell -c '[ \"\$(pwd)\" = /workspace ] && [ ! -e $proj ]' < /dev/null"
check "flags work in either order" bash -c \
    "cd $proj && $SB --shell --scratch -c '[ \"\$(pwd)\" = /workspace ]' < /dev/null"
check "runs in \$HOME" bash -c "cd $HOME && $SB --scratch --shell -c true < /dev/null"
rm "$proj/.claude-sandbox.Dockerfile"

echo
echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
