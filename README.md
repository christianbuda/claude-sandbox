# claude-sandbox

Run [Claude Code](https://docs.claude.com/en/docs/claude-code) inside a docker
container that can only reach the folders you choose.

> Unofficial community project, not affiliated with or endorsed by Anthropic.

- **A clear boundary.** The agent sees your project and the folders you list
  in a config file, nothing else. An `rm -rf` or an edit in the wrong place
  cannot reach the rest of the machine.
- **A free hand inside.** The agent has sudo, apt, uv and pixi, and can make
  its environment changes permanent through a per-project Dockerfile.
- **Nothing lost.** Login, settings, plugins, status line, GPUs and chat
  history keep working. Chats are shared with the host claude, so you can
  resume a sandboxed chat outside the sandbox and the other way round.
- **One bash script.** No daemon, no extra service: a wrapper around
  `docker run` you can read in a few minutes.

Inspired by [claude-pod](https://github.com/trekhleb/claude-pod),
[sbox](https://github.com/streamingfast/sbox) and Anthropic's
[devcontainer](https://docs.claude.com/en/docs/claude-code/devcontainer).

## Requirements

- Linux with docker, and your user in the `docker` group.
- Claude Code on the host, installed with the
  [native installer](https://docs.claude.com/en/docs/claude-code/setup)
  (`~/.local/bin/claude`). The container runs this binary, so there is one
  install to keep updated.
- `jq` and `git` on the host.
- For GPUs: the
  [NVIDIA container toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/).

## Quick start

```bash
git clone https://github.com/christianbuda/claude-sandbox.git && cd claude-sandbox
./install.sh                         # builds the image (5-10 min), links claude-sandbox into ~/.local/bin

cd ~/my-project
touch .claude-sandbox                # "mount this project"
claude-sandbox                       # Claude Code, sandboxed
```

Optionally, make it the default (put this in `~/.bashrc` or `~/.bash_aliases`):

```bash
alias claude=claude-sandbox          # the host claude is still `command claude`
```

## Usage

```bash
claude-sandbox                       # same arguments as claude, e.g. --resume, -p "..."
claude-sandbox --shell               # bash in the same container setup
claude-sandbox --shell -c 'nvidia-smi'
claude-sandbox --scratch             # scratch session from any folder, even a project or ~
```

Wrapper flags (`--scratch`, `--shell`) go first, in any order; everything
after them is passed to claude (or bash).

The project is the git root of the current folder (or the folder itself
outside a repo). The wrapper refuses to run if that is `$HOME` or `/`, except with `--scratch`.

There are two modes:

- **With a `.claude-sandbox` file** in the project root: the project is
  mounted read-write at the same path as on the host, and Claude starts in
  your current folder. The same path means chats are stored per project, and
  the host claude can resume them. The project is marked as trusted, so
  Claude does not ask.
- **Without it**, or with `--scratch`: a scratch session. The project is
  *not* mounted. Claude works in an empty `/workspace`, which is deleted on
  exit. Forgetting the config therefore never exposes a project. `--scratch`
  also ignores the config and `.claude-sandbox.Dockerfile`: you get the
  defaults and the base image.

Claude also receives a short generated system prompt that lists what is
mounted, whether sudo works, which GPUs are visible and how to keep
environment changes. It is passed with `--append-system-prompt`, so you
cannot pass that flag yourself.

## Config file: `.claude-sandbox`

One `key value` per line; `#` starts a comment. The file is parsed, never
executed, and an unknown key is an error. An empty file is valid and just
means "mount this project". See
[`.claude-sandbox.example`](.claude-sandbox.example) for a commented copy.

| Key | Values | Default | Effect |
|---|---|---|---|
| `mount` | `SRC:DST` or `SRC:DST:ro` | none | Extra folder. Repeatable. A relative `SRC` is relative to the project, `~` is expanded. A missing `SRC` is an error. |
| `gpus` | `all`, or a list like `0,1` | none | GPUs visible in the container. |
| `shm` | a size like `32g` | `16g` | Size of `/dev/shm`. Docker's 64 MB is too small for PyTorch DataLoader workers. |
| `sudo` | `yes`, `no` | `yes` | `no` drops every extra privilege. |
| `docker-socket` | `yes`, `no` | `no` | Gives the agent the host's docker. See [Security](#security). |
| `runtime` | a runtime name, e.g. `sysbox-runc` | docker's default | Container runtime. |

Example:

```
mount  /data/eeg:/data/eeg:ro
mount  ../shared-results:/results
gpus   0,1
```

## Keeping environment changes: `.claude-sandbox.Dockerfile`

Anything installed with apt inside the container is gone on exit. To keep
it, add it to `.claude-sandbox.Dockerfile` in the project root:

```dockerfile
FROM claude-sandbox-yourusername
RUN sudo apt-get update && sudo apt-get install -y --no-install-recommends ffmpeg
```

If this file exists, it is built at every launch (about 1 s when nothing
changed), and the result replaces the base image for this project. It is
built without a build context: `COPY` does not work, and the project is never
sent to docker.

The agent may edit this file, and the generated system prompt tells it how.
That is safe: a Dockerfile changes what is *installed*, not what the
container can *reach*, which only `.claude-sandbox` controls (and that file
is read-only inside).

## What the container sees

`~` is your host home, mounted at the same path.

| Path | Access |
|---|---|
| Project (only with `.claude-sandbox`) | read-write |
| `.claude-sandbox`, `.git/hooks`, `.git/config`, `.claude/settings.json`, `.mcp.json` | read-only (if they exist) |
| `.claude-sandbox.Dockerfile`, everything else in the project | read-write |
| `~/.claude` | read-only, except `projects todos plans file-history session-env shell-snapshots paste-cache history.jsonl .credentials.json` |
| `~/.claude.json` | a fresh copy at each launch; changes made inside are discarded |
| `~/.gitconfig`, `~/.config/ccstatusline` | read-only (if they exist) |
| Host Claude Code binary | read-only, at `/usr/local/bin/claude` |
| `~/.cache`, `~/.local/share/uv`, `~/.npm` | docker volumes `claude-sandbox-$USER-{cache,uv,npm}`: kept between sessions, not shared with the host |
| `mount` entries | as configured |
| SSH keys, git tokens, the rest of the host | not visible |

## How it works

There are four files:

- **`Dockerfile`**: the base image `claude-sandbox-$USER`. Ubuntu with common
  tools (git, Python, Node, uv, pixi, LaTeX, docker CLI) and a copy of your
  user with the same name, UID, GID and home path as on the host. Files
  written in mounted folders therefore belong to you, and paths match the
  host.
- **`install.sh`**: builds that image from scratch and links the wrapper into
  `~/.local/bin`.
- **`claude-sandbox`**: the wrapper. At each launch it finds the project root,
  reads `.claude-sandbox`, builds the list of mounts, builds the project
  Dockerfile if there is one, and runs `claude` in a new container
  (`docker run --rm`) with the generated system prompt.
- **`test.sh`**: automated checks of everything above.

`~/.claude` is mounted read-only with a short list of writable entries
(an *allowlist*), instead of read-write with a list of protected entries.
Any new file Claude adds there in the future is therefore protected by
default. If something breaks, Claude fails loudly instead of silently
writing somewhere it should not.

`~/.claude.json` is replaced by a copy because it can define MCP servers,
which are programs the host claude starts. If the agent could edit it, it
could make the host run something outside the sandbox.

## Security

What this protects against: **mistakes**. Commands and edits cannot reach
anything outside the mounted folders. It also gives partial protection
against prompt injection: files that host tools run later (git hooks, Claude
hooks and MCP config, the status line) are read-only, so the agent cannot
plant commands that run on the host.

What it does not protect against:

- **Network.** The container has full network access. Anything mounted,
  including your Claude login token, could be sent out.
- **Files created later.** Protected project files are mounted read-only only
  if they exist at launch. If a project has no `.claude/settings.json` or
  `.mcp.json`, the agent can create one, and the host claude will read it.
- **`.claude/settings.local.json` and `CLAUDE.md`** are writable. The host
  claude reads them, so the agent can change how the host claude behaves in
  that project.
- **sudo** (on by default) makes escaping through a kernel bug easier.
  Read-only mounts stay read-only: docker's default capabilities do not allow
  remounting.
- **`docker-socket yes`** removes the boundary completely: the agent can start
  a container that mounts the whole host. A warning is printed at launch.

Git push credentials are deliberately not mounted: push from the host.

## Customizing

- **Mount lists**: the read-only project paths (`PROTECTED_PATHS`), read-only
  home paths (`HOME_RO_PATHS`) and writable `~/.claude` entries
  (`CLAUDE_RW_DIRS`, `CLAUDE_RW_FILES`) are plain arrays at the top of
  `claude-sandbox`.
- **Base packages**: edit the `apt-get install` line in `Dockerfile`, then run
  `./install.sh`. For a single project, use `.claude-sandbox.Dockerfile`
  instead.

## Updating and uninstalling

- **Claude Code** updates on the host as usual; the sandbox uses the new
  version at the next launch.
- **System packages**: run `./install.sh` again. It rebuilds the base image
  from scratch, and project images rebuild at their next launch. It ends with
  `docker image prune -f`, which removes *all* untagged images on the docker
  host, not only the old sandbox image.
- **Uninstall**:

  ```bash
  rm ~/.local/bin/claude-sandbox
  docker image rm claude-sandbox-$USER            # plus any claude-sandbox-$USER-<project>-* images
  docker volume rm claude-sandbox-$USER-cache claude-sandbox-$USER-uv claude-sandbox-$USER-npm
  rm -rf ~/.cache/claude-sandbox
  ```

## Troubleshooting

- **Claude reports it cannot write a file in `~/.claude`.** A new Claude
  version writes somewhere new. Add the entry to `CLAUDE_RW_DIRS` or
  `CLAUDE_RW_FILES` in `claude-sandbox`.
- **`mkdir /home/<you>/.claude: permission denied` from docker, on a machine
  where your home is on NFS.** The docker daemon runs as root, and NFS's
  default `root_squash` turns root into `nobody`, which cannot enter your
  home. Either the NFS server exports your home with `no_root_squash` (ask
  your admin; ideally also mount `/home` with `nosuid` on the server), or you
  make your home traversable with `chmod o+x ~`. Note that this lets any user
  open your world-readable files if they know the path.
- **Several machines sharing one home.** Run `./install.sh` on each: every
  docker daemon has its own images and volumes. Config files are shared, so a
  project's `gpus` or `runtime` must exist on every machine you launch it
  from.
- **Claude refuses to start with "Temp directory /tmp/claude-<uid> is owned by
  uid 0".** The project lives inside `/tmp/claude-<uid>`. Docker creates the
  parent folders of a mount as root, and Claude then refuses that folder.
  Move the project elsewhere.
- **Paths containing `:`** cannot be used in `mount` lines.

## Tests

```bash
./test.sh
```

Runs about 30 automated checks (mounts, read-only paths, both modes, sudo,
GPUs, config errors, project Dockerfile, docker socket) in a temporary
folder. Login, chat resume, status line and plugins need a manual check.

## Future work

- Network firewall with a domain allowlist.
- An inner docker daemon under sysbox instead of the host socket.
- A global config file, if per-project configs start repeating.

## License

[MIT](LICENSE)
