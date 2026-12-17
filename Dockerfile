# Base image for claude-sandbox. Built by install.sh with the host user's
# name, UID, GID and home path, so files written in mounted folders keep the
# right owner and paths match the host.
FROM ubuntu:26.04

ARG USERNAME
ARG UID
ARG GID
ARG HOME_DIR

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        git curl ca-certificates jq ripgrep less make sudo \
        python3 nodejs npm \
        texlive-latex-extra texlive-science texlive-bibtex-extra biber latexmk \
    && rm -rf /var/lib/apt/lists/*

# docker CLI: only used when a project sets `docker-socket yes`.
COPY --from=docker:cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=ghcr.io/astral-sh/uv:latest /uv /uvx /usr/local/bin/
RUN curl -fsSL https://pixi.sh/install.sh | PIXI_HOME=/usr/local PIXI_NO_PATH_UPDATE=1 bash

# Recreate the host user. Ubuntu images ship a user with UID 1000, which
# would clash if the host user also has UID 1000, so remove any such user first.
RUN if getent passwd "$UID" >/dev/null; then userdel -r "$(getent passwd "$UID" | cut -d: -f1)"; fi \
    && if ! getent group "$GID" >/dev/null; then groupadd -g "$GID" "$USERNAME"; fi \
    && mkdir -p "$(dirname "$HOME_DIR")" \
    && useradd -m -d "$HOME_DIR" -u "$UID" -g "$GID" -s /bin/bash "$USERNAME" \
    && echo "$USERNAME ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/sandbox-user \
    && mkdir /workspace && chown "$UID:$GID" /workspace

USER $USERNAME
# Named volumes are mounted on these. If the folders did not exist in the
# image, docker would create them owned by root.
RUN mkdir -p "$HOME_DIR/.cache" "$HOME_DIR/.local/share/uv" "$HOME_DIR/.npm"

# Last layer, so that updating Claude does not rebuild everything above.
RUN curl -fsSL https://claude.ai/install.sh | bash
ENV PATH="$HOME_DIR/.local/bin:$PATH" \
    DISABLE_AUTOUPDATER=1

WORKDIR /workspace
