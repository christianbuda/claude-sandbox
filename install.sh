#!/usr/bin/env bash
# Build the base image from scratch and put claude-sandbox on the PATH.
# Run it again to update Claude Code or the system packages (takes ~5-10 min).
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
image="claude-sandbox-$(echo "$USER" | tr '[:upper:]' '[:lower:]')"

docker build --pull --no-cache \
    --build-arg USERNAME="$USER" \
    --build-arg UID="$(id -u)" \
    --build-arg GID="$(id -g)" \
    --build-arg HOME_DIR="$HOME" \
    -t "$image" "$repo_dir"

# The previous base image is now untagged: remove it.
docker image prune -f

mkdir -p "$HOME/.local/bin"
ln -sf "$repo_dir/claude-sandbox" "$HOME/.local/bin/claude-sandbox"

echo
echo "Built image $image and linked $HOME/.local/bin/claude-sandbox."
echo "Optional, in your ~/.bashrc (host claude stays available as 'command claude'):"
echo "    alias claude=claude-sandbox"
