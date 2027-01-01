# devcontainer-dotfiles

Shell commands that start the dev container of any project with my own editor, git setup and command line tools in it. This is my personal taste, but it holds no personal data, so you can use it as it is or fork it.

## Requirements

On your computer:

- zsh, git and [jq](https://jqlang.org)
- the [`devcontainer` CLI](https://github.com/devcontainers/cli)
- Docker, through [Colima](https://github.com/abiosoft/colima) or Docker Desktop
- optional: [Rex](https://www.superlogical.com/rex), for terminal sessions that run in the container

The project needs a dev container configuration, usually `.devcontainer/devcontainer.json`, and an image with zsh and git that is based on Debian 13, Ubuntu 24.04 or newer. On an older one on Apple Silicon, the newest `tree-sitter` doesn't start, so Neovim can't build its language parsers and most languages get no tree-sitter highlighting.

If your image has no zsh, `dc` stops with `zsh: executable file not found`. To install it, add the official `common-utils` feature with its default options to the project's `devcontainer.json` and [recreate the container](#commands). This also gives the container's non-root user sudo without a password. For example, with the Debian image of [mise-devcontainer](https://github.com/timswinkels/mise-devcontainer), which leaves out zsh and sudo on purpose:

```json
{
  "image": "ghcr.io/timswinkels/mise-devcontainer:debian",
  "features": {
    "ghcr.io/devcontainers/features/common-utils:2": {}
  }
}
```

Some Debian 13 images from Docker Hub, such as `python:3.13`, need one more line, or the build stops with `has no installation candidate`. Their package lists are incomplete, and `common-utils` renews them when it runs first:

```json
"overrideFeatureInstallOrder": ["ghcr.io/devcontainers/features/common-utils"]
```

## Quick start

```sh
git clone https://github.com/timswinkels/devcontainer-dotfiles.git ~/devcontainer-dotfiles

# The name and email for your commits in the container
git config --file ~/.gitconfig.local user.name "Your Name"
git config --file ~/.gitconfig.local user.email <your email address>
```

The clone can be in any folder; the examples here use this one. Add this line to `~/.zshrc` and open a new terminal:

```sh
source ~/devcontainer-dotfiles/dc.zsh
```

With Colima, also set `forwardAgent: true` in `~/.colima/default/colima.yaml` and run `colima stop && colima start`. This stops your running containers. You can skip it if you always use `dc-up --no-agent`.

Then, in a project folder:

```sh
dc-up
dc
```

The first `dc-up` in a project takes longer, because it builds an image with the tools.

## Commands

Run these in the project folder:

| Command | Does |
|---|---|
| `dc-up` | Starts the container, with the tools and config from this repo |
| `dc-up --no-agent` | The same, without access to your ssh-agent |
| `dc` | Opens zsh in the container |
| `dc-exec <command>` | Runs a command in the container |
| `dc-build` | Builds the project's own image, without the tools |
| `dc-stop` | Stops **all** dev containers on this machine, not only this project's |
| `dc-rm` | Removes **all** dev containers on this machine, not only this project's |

`dc-stop` and `dc-rm` include the other containers of the same Docker Compose projects, such as databases.

`dc-up` passes other options on to `devcontainer up`. It reuses an existing container as it is. To pick up changes, recreate the container:

```sh
dc-up --remove-existing-container
```

This usually brings back the same versions of the tools, because Docker reuses the layers of an earlier build. A new project on the same base image usually gets them too. For the newest tools, build all features again, which takes a few minutes:

```sh
dc-up --remove-existing-container --build-no-cache
```

Most features ask GitHub for the newest release without logging in. GitHub allows 60 such calls an hour for each IP address, and a build without cache makes about 10. Over the limit, a build that makes these calls fails, also on a first `dc-up`, often with an unclear error such as `gzip: stdin: not in gzip format`. Wait an hour and try again. With `--remove-existing-container`, the old container is already gone by then.

**Recreating deletes everything that exists only in the container**, such as commits you haven't pushed in a repo that you cloned there.

If `dc-up` says that the setup is not finished, fix the cause and run the same command with `--remove-existing-container` added at the end. Without that option, `dc-up` may skip the step that failed and still report success. If only `postStartCommand` failed and you don't have to change `devcontainer.json`, you can keep the container: run `docker stop <container>` and then `dc-up` again. An existing container keeps the commands it was created with.

## What dc-up adds

**Tools**, as the dev container features listed in `features.json`. Edit that file to change them. The install scripts of most are pinned to an exact build; `devcontainer features info manifest <feature>:1` shows the current one. `sshd`, `rex`, `neovim` and `agent-skills` follow major version 1. The tools themselves are the newest release at the moment the image is built, except the apt packages, which come in the distro's version. Those are a C compiler and `python3` for Neovim; the project's own Python stays first on the path.

**Config**, by cloning this repo from GitHub inside the container and running `install.sh`. **Changes you haven't pushed are not included**, and neither are other branches than the default one. Edits to `dc.zsh`, `features.json` and `ssh_config` do work without pushing, because those are read from your own clone.

To use a fork, set its URL before you load `dc.zsh`. The container must be able to clone it:

```sh
DC_REPO_URL=https://github.com/<you>/devcontainer-dotfiles
source ~/devcontainer-dotfiles/dc.zsh
```

`install.sh` can safely run more than once. It:

- Warns if `nvim`, `lazygit`, `delta`, `zoxide` or `ink` is missing. It doesn't install them.
- Links `nvim/` and `lazygit/` into the home folder of the container. Existing files are kept as `*.bak`, or `*.bak.1` and so on if that name is taken.
- Includes `git/gitconfig` at the top of the container's own `~/.gitconfig`. What the project sets in that file stays, and overrides the shared settings.
- Sets your git name and email, and adds the host keys of github.com and gitlab.com to `known_hosts`.
- Adds a small block to the container's `~/.zshrc`: the timezone of your computer, a few aliases, the ssh-agent and zoxide. The timezone is only set when the container is created. With zoxide, `cd` also jumps to folders you visited before. `dc-up` looks for this block and warns when it is missing, because then `install.sh` did not run or did not finish.
- Installs the Neovim plugins, in the versions of `nvim/lazy-lock.json`. Neovim still adds language parsers and tools the first time you open a file. Many of these tools, such as prettier and the TypeScript server, install through npm, so they need Node with npm in the container.

## Agent skills

To get your own agent skills in every container, put them in a git repo and set its URL in `~/.zshrc`:

```sh
DC_SKILLS_REPO=git@github.com:<you>/<your skills repo>.git
```

The [`agent-skills`](https://github.com/timswinkels/devcontainer-features/tree/main/src/agent-skills) feature clones the repo in the container and links the skills. `features.json` also turns on the files for Claude Code, such as subagents and `CLAUDE.md`. Its page has the layout of the repo and the options for other agents.

- **Changes you haven't pushed are not included.** After a push, run `dc-up` again to pull them. The container doesn't have to be recreated.
- A private repo needs an SSH URL and your ssh-agent, so it can't be cloned or pulled with `--no-agent`.

## SSH agent

**Any code in the container can use the keys in your ssh-agent**, for example to push to your repos. Use an ssh-agent that asks before each use. To keep the agent out of a container:

```sh
dc-up --no-agent
```

**This does not make an untrusted project safe.** Its `devcontainer.json` can run commands on your computer and mount your files, also without the agent. Read it before you run `dc-up`.

`--no-agent` has to be the first option. It has no effect on a container that already exists. To take the agent away from one, run `dc-up --no-agent --remove-existing-container`.

With the agent, git over SSH works in the container without copying keys. `dc-up` mounts the agent socket that Colima and Docker Desktop offer at `/run/host-services/ssh-auth.sock`. Other Docker setups don't have that path, so use `--no-agent` there.

- Colima uses the agent that `SSH_AUTH_SOCK` points to when it starts.
- After Colima restarts or your computer wakes up, the container can hold a stale socket. Recreate it with `dc-up --remove-existing-container`.

## Git name and email

`dc-up` reads them from `~/.gitconfig.local` and passes on only those two values, when it creates the container. After changing them, run `dc-up --remove-existing-container`.

They win over a name and email that the project sets globally before the dotfiles are installed, such as in `postCreateCommand`. To use others in a container, set them in the repo itself or in the container's `~/.gitconfig.local`.

Your git config files are never mounted. Git can run commands from its config, so a container that could write to such a file could make your computer, or another container, run anything.

## Using the config on your own computer

The Neovim, lazygit and git config also work outside containers. Move your existing config aside first.

```sh
mkdir -p ~/.config
ln -s ~/devcontainer-dotfiles/nvim ~/.config/nvim

# lazygit on macOS
mkdir -p ~/Library/"Application Support"/lazygit
ln -s ~/devcontainer-dotfiles/lazygit/config.yml ~/Library/"Application Support"/lazygit/config.yml

# lazygit on Linux
mkdir -p ~/.config/lazygit
ln -s ~/devcontainer-dotfiles/lazygit/config.yml ~/.config/lazygit/config.yml
```

For lazygit, link only the file. On macOS it keeps a list of your recent repos in the same folder, and that list should not end up in this public repo.

For git, keep your own `~/.gitconfig` and put this at the top:

```ini
[include]
	path = ~/devcontainer-dotfiles/git/gitconfig
```

`git/gitconfig` turns on delta, adds `git lg`, only allows fast-forward pulls and names the first branch of a new repo `main`. Settings below the include override it.

Don't link `~/.gitconfig` itself: `git config --global` would then write into this public repo. The shared file includes `~/.gitconfig.local`, so your name and email work here too.

`nvim/` is based on the [LazyVim](https://www.lazyvim.org) starter and needs the [same tools](https://www.lazyvim.org/#%EF%B8%8F-requirements). Updating plugins changes `nvim/lazy-lock.json` in your clone.

[delta](https://github.com/dandavison/delta) renders the diffs in git and lazygit. Without it, git falls back to `less` and `cat`. The colours are made for a dark background. In lazygit, `|` switches between a unified and a side-by-side view.

## Rex

The [`rex`](https://github.com/timswinkels/devcontainer-features/tree/main/src/rex) and `sshd` features run a Rex server in every container. It listens on a Unix socket only, and no port is published. If you don't use Rex, remove both from `features.json`.

To connect, put this line at the top of `~/.ssh/config`:

```
Include ~/devcontainer-dotfiles/ssh_config
```

If Rex is installed on your computer, `dc-up` registers the container as the Rex host `dc-<folder name>`, in lowercase. It also allows the keys in your ssh-agent to log in; for that it copies only the public keys, also with `--no-agent`. Connect with the Rex app, or with:

```sh
rex -S dc-<folder name> ls
```

`ssh_config` connects by running `sshd -i` in the container through `docker exec`. Host keys are not checked: they change on every rebuild, and the connection never leaves your computer. The file expects Docker at `/opt/homebrew/bin/docker`; change that if `command -v docker` prints another path.

Good to know:

- Only Ed25519 and RSA keys that are in the agent when `dc-up` runs are allowed. After a reboot, load them first and run `dc-up` again.
- If something other than `dc-up` recreates the container, such as VS Code, the Rex host points at the old one until the next `dc-up`.
- Two project folders with the same name share one Rex host: the last `dc-up` wins.
- Your other devices that follow your Rex home list the `dc-*` hosts too, but only this computer can reach them. Remove one with `rex hosts remove dc-<folder name>`.
- The `sshd` feature also starts its own server on port 2222. Rex doesn't use it, so `dc-up` turns off password login and makes the server listen inside the container only. If the project publishes port 2222 of the dev container, the server keeps listening on all addresses of the container, so other containers on the same network can reach it too. A container that `dc-up` already limited stays that way until you recreate it.

## Leak check

This repo is public. Git hooks scan changes with [gitleaks](https://github.com/gitleaks/gitleaks) when you commit, and again when you push. They refuse:

- secrets, email addresses, and home paths with a username in them, in files, commit messages and the messages of annotated tags;
- commits and annotated tags made with an address other than a GitHub noreply address;
- everything, if gitleaks is not installed.

Tags are only checked when you push.

Git doesn't turn on hooks from a cloned repo. If you want to commit here or in a fork, do that once after cloning. Set your noreply address too; you find it in your GitHub email settings:

```sh
cd ~/devcontainer-dotfiles
git config core.hooksPath .githooks
git config user.email <your noreply address>
```

This is a safety net, not a guarantee. It doesn't recognise names, employers or internal URLs, and it skips file names, binary files and some lock files. If a tag points to another tag, it only checks the outer one.

To scan the history of all branches:

```sh
gitleaks git --log-opts="-m --all" --redact
```

Check that the number of commits it reports is not 0: gitleaks also says "no leaks found" when it could not read any.

If a secret does get published, revoke it first. Rewriting history is not enough, because GitHub keeps serving the old commits to anyone who has their ID.

GitHub Actions tests every pull request and every push to `main`: `test/dc-up.sh` runs `dc-up` on the two example projects in `test/` and checks the tools, the Python version, the git settings and the SSH port. A run can fail because GitHub's [limit for calls without logging in](#commands) is used up; rerun the failed job later.
