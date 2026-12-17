# claude-sandbox

Run [Claude Code](https://docs.claude.com/en/docs/claude-code) inside a docker
container that can only reach the folders you choose. Inside, the agent can
change its environment freely (sudo, apt, uv, pixi), and keep those changes
through a per-project Dockerfile. Login, settings, plugins, chat history and
GPUs keep working.

Inspired by [claude-pod](https://github.com/trekhleb/claude-pod),
[sbox](https://github.com/streamingfast/sbox) and Anthropic's devcontainer.

## Install

Requires Linux, `jq`, docker (your user in the `docker` group), Claude Code
installed on the host with the native installer (`~/.local/bin/claude`) and,
for GPUs, the NVIDIA container toolkit.

```bash
./install.sh
```

This builds the image `claude-sandbox-$USER` from scratch (5–10 min) and links
`claude-sandbox` into `~/.local/bin`. Run it again to update the system
packages. Claude Code is not in the image: the container runs the host's
binary (mounted read-only), so it is always the same version as on the host. Note: it ends with `docker image prune -f`, which removes
*all* dangling images on the docker host, not only the old sandbox image.

Optionally add `alias claude=claude-sandbox` to `~/.bashrc`; the host claude
stays available as `command claude`.

## Usage

```bash
cd my-project
claude-sandbox                 # same arguments as claude, e.g. --resume
claude-sandbox --shell         # bash in the same container setup
claude-sandbox --shell -c 'nvidia-smi'
```

The project is the git root of the current folder (or the folder itself
outside a repo). The wrapper refuses to run if that is `$HOME` or `/`.

- **No `.claude-sandbox` file**: throwaway session. The project is *not*
  mounted; Claude works in `/workspace`, which is deleted on exit.
- **`.claude-sandbox` file present**: the project is mounted read-write at the
  same path as on the host. Same path means chats are stored per project and
  can be resumed both inside and on the host.

Claude gets a short generated system prompt (`--append-system-prompt`) that
lists the mounts, says whether sudo works, which GPUs are visible, and how to
keep environment changes.

## Config file: `.claude-sandbox`

See [`.claude-sandbox.example`](.claude-sandbox.example) for a commented copy
with every key. One `key value` per line, `#` starts a comment. The file is
parsed, never run.
An unknown key is an error. An empty file is valid: it just means "mount this
project".

```
mount  /data/eeg:/data:ro      # repeatable; SRC:DST[:ro]; relative SRC = relative to project; ~ is expanded
gpus   all                     # or 0,1 ; default: no GPUs
shm    16g                     # /dev/shm size, default 16g (PyTorch DataLoader workers need it)
sudo   no                      # default yes; no = drop all capabilities
docker-socket yes              # default no; see Security
runtime sysbox-runc            # default: docker's default runtime
```

## Keeping environment changes: `.claude-sandbox.Dockerfile`

Anything installed with apt inside the container is gone on exit. To keep it,
put it in `.claude-sandbox.Dockerfile` at the project root:

```dockerfile
FROM claude-sandbox-yourusername
RUN sudo apt-get update && sudo apt-get install -y --no-install-recommends ffmpeg
```

If the file exists, it is built at every launch (about 1 s when nothing
changed) and used instead of the base image. It is built without a build
context, so `COPY` does not work, and the project is never sent to docker.
The agent may edit this file: a Dockerfile can change what is installed, but
not what the container can reach.

## What the container sees

`~` is your host home, mounted at the same path.

| Path | Access |
|---|---|
| Project (only with `.claude-sandbox`) | read-write |
| `.claude-sandbox`, `.git/hooks`, `.git/config`, `.claude/settings.json`, `.mcp.json` | read-only (if they exist) |
| `.claude-sandbox.Dockerfile`, everything else in the project | read-write |
| `~/.claude` | read-only, except `projects todos plans file-history session-env shell-snapshots paste-cache history.jsonl .credentials.json` |
| `~/.claude.json` | a copy, refreshed at each launch; changes made inside are discarded. With `.claude-sandbox`, the copy marks the project as trusted, so Claude does not ask |
| `~/.gitconfig`, `~/.config/ccstatusline` | read-only (if they exist) |
| Host Claude Code binary | read-only, at `/usr/local/bin/claude` |
| `~/.cache`, `~/.local/share/uv`, `~/.npm` | docker volumes `claude-sandbox-$USER-{cache,uv,npm}`, kept between sessions, not shared with the host |
| `mount` entries | as configured |
| SSH keys, gh token, the rest of the host | not visible |

The lists of read-only project paths, read-only home paths and writable
`~/.claude` entries are arrays at the top of `claude-sandbox`. If Claude fails because it cannot write
something in `~/.claude`, add it to `CLAUDE_RW_DIRS` or `CLAUDE_RW_FILES`.

## Security

What this protects against: mistakes. An `rm -rf` or an edit to the wrong
file cannot reach anything outside the mounted folders. It also gives partial
protection against prompt injection: files that host tools run later (git
hooks, Claude hooks and MCP config, the status line) are read-only, so the
agent cannot plant commands that run on the host.

What it does not protect against:

- **Network.** The container has full network access. Anything mounted,
  including your Claude login token, could be sent out.
- **Files created later.** Protected project files are mounted read-only only
  if they exist at launch. If a project has no `.claude/settings.json` or
  `.mcp.json`, the agent can create one, and host claude will read it.
- **`.claude/settings.local.json` and `CLAUDE.md`** are writable. Host claude
  reads them, so the agent can change how host claude behaves in that project.
- **sudo** (on by default) makes escaping through a kernel bug easier. Read-only
  mounts stay read-only: docker's default capabilities do not allow remounting.
- **`docker-socket yes`** removes the boundary completely: the agent can start a
  container that mounts the whole host. A warning is printed at launch.
- Git push credentials are deliberately not mounted: push from the host.

## Tests

```bash
./test.sh
```

Runs automated checks (mounts, read-only paths, throwaway mode, sudo, GPUs,
config errors, project Dockerfile, docker socket) in a temporary folder.
Login, chat resume, status line and plugins need a manual check.

## Future work

- Network firewall with a domain allowlist.
- An inner docker daemon under sysbox instead of the host socket.
- A global config file, if per-project configs start repeating.
