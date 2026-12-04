# Raptor

A keyboard-first launcher for [Rex](https://www.superlogical.com/rex/docs). Find a session or project, then switch to it or open it where you want to work.

https://github.com/user-attachments/assets/75dc5da1-8e06-4c9d-a917-6723bc4f7aec

| Search and switch | Pinned sessions |
| --- | --- |
| ![Search sessions and projects](docs/screenshots/search.png) | ![Pinned session shortcuts](docs/screenshots/sessions.png) |

| Pull request form | Worktree form |
| --- | --- |
| ![Pull request checkout form](docs/screenshots/pull-request.png) | ![Create a Worktrunk worktree](docs/screenshots/worktree-create.png) |

[More screenshots](docs/screenshots/README.md)

## Why Raptor

- **Find and switch fast.** Search live sessions and project directories across Rex hosts. Open as a session, tab, shell, or pane split; open a directory to start a session there.
- **Keep favorites close.** Pin sessions and directories. Jump to pinned sessions from anywhere in Rex with `⌃⌘1`–`⌃⌘9`.
- **Work in parallel.** Create and open Git worktrees using [Worktrunk](https://github.com/bvdeenen/worktrunk) for branch-aware paths and cleanup. `⇧⌘N` opens the form; `⌘⌥N` instantly creates a worktree, switches to its new session, and starts Pi.
- **Review PRs in context.** Paste a GitHub pull-request URL to create or reuse its worktree and open it in a session or tab.
- **Stay safe.** Worktree deletion checks status and branch integration before removal; closing a session requires explicit consent.

## Install

Requires macOS 14+, Rex, Git, [zoxide](https://github.com/ajeetdsouza/zoxide), [Worktrunk](https://github.com/bvdeenen/worktrunk), and [gh](https://cli.github.com/) for pull requests. Homebrew installs zoxide, Worktrunk, and gh for you.

```sh
brew install alienxp03/tap/raptor
raptor init
rex config reload
```

`raptor init` adds the plugin and default Rex bindings to your config.

## Native Rex picker

The main `raptor` action now opens Rex's native command palette. Search the
shared session/project catalog and press Return to switch sessions or open a
project as a session. You can also submit an existing directory path, including
`~/…`. Rows retain host labels, pins and activity status from Raptor's backend.

This first native version uses a snapshot, with up to 1,999 catalog rows; Rex
handles filtering. Choose **Full Raptor picker…**, or run **Raptor: Full Picker**
from Rex's command palette, for inline pinning, rename, cleanup, tabs and splits.
Worktree and PR forms still use the rich Mac picker. Older Rex servers without
`rex.ui.pick` keep using that picker automatically.

Rex broadcasts native prompts to eligible connected apps: the first answer or
cancellation wins. Native prompts must be called directly by a named action;
custom wrappers using `rex.invoke("raptor")` cannot show them. Bind keys directly
to `"raptor"` instead.

## Shortcuts

| Key | Action |
| --- | --- |
| `⇧⌘O` | Open Raptor |
| `⇧⌘C` | Check out a pull request |
| `⇧⌘N` | Create a worktree (form) |
| `⌘⌥N` | Instant agent worktree in a new session, on this Mac or a remote host (remote: plain git over SSH) |
| `⌘⌥C` / `⌘⌥X` | Claude / Codex in a new tab of this session, in the current directory, on this Mac or a remote host (bind yourself) |
| `⇧⌘L` | List, open, or delete the current repo's worktrees |
| `⇧⌘P` | Pin or unpin the selected session or directory |
| `⌃⌘1`–`⌃⌘9` | Jump to a pinned session, Rex-wide |
| `⌃P`, then `H J K L` | Choose a pane split on the same host. Use Session to open a directory on another host. |

In the full Mac picker, type to search; `↑`/`↓` or `Ctrl+J`/`Ctrl+K` moves through results. `Ctrl+O` changes the open target. `⌘/` shows the searchable, context-sensitive shortcut list.

## Customize keybindings

`raptor init` adds these default Rex bindings. You can add alternatives or replace defaults in your Rex config (`~/.config/rex/init.lua`). Keep custom lines outside the `raptor` managed block so `raptor init` preserves them.

| Default key | Rex action | What it does |
| --- | --- | --- |
| `⇧⌘O` | `raptor` | Open the picker |
| `⇧⌘C` | `raptor_pr_open` | Check out a pull request |
| `⇧⌘N` | `raptor_worktree_new` | Open the create-worktree form |
| `⌘⌥N` | `raptor_worktree_agent` | Create an instant Pi worktree |
| `⌘⌥C` | `raptor_agent_here_claude` | Open Claude in a new tab of this session, in the current pane's directory (not added by `raptor init`; bind it yourself) |
| `⌘⌥X` | `raptor_agent_here_codex` | Open Codex in a new tab of this session, in the current pane's directory (not added by `raptor init`; bind it yourself) |
| `⇧⌘L` | `raptor_worktrees` | List the focused repo's worktrees (not added by `raptor init`; bind it yourself) |
| `⌃⌘1`–`⌃⌘9` | `raptor_pin_1`–`raptor_pin_9` | Jump to a pinned session |

To change what a key does, bind that same key again; the later binding wins, so no unbind is needed. To move Raptor to a new key and free the old one, add this after the managed block:

```lua
rex.unbind("shift+cmd+o", "raptor")
rex.bind("ctrl+cmd+o", "raptor")
```

To keep the default and add an alternative, just add the new `rex.bind`. Reload with `rex config reload`. Other shortcuts in the picker are app-level; view the full current list with `⌘/`.

## Opening animation

The Lua setup option `open_animation` defaults to `true`. To disable it:

```lua
dofile(os.getenv("HOME") .. "/.config/rex/raptor/init.lua").setup({ open_animation = false })
```

Run `rex config reload` after changes. Reduce Motion always disables the window animation. Row animations are unchanged.

## Worktree

Raptor uses [Worktrunk](https://worktrunk.dev/) to create and manage worktrees. Configure worktree paths in [Worktrunk's config](https://worktrunk.dev/config/) and hooks in its [hook config](https://worktrunk.dev/hook/). Use `wt list` and `wt remove` to manage worktrees outside Raptor. Project setup hooks run visibly in the destination terminal.

## Remote hosts

The picker always draws on this Mac. With a remote Rex session focused, Raptor reads the app's client identity from the local Rex server, so `⇧⌘O` still opens.

- `⇧⌘N` on a remote pane opens the same native Create worktree form. Git runs on that host over SSH (the host label must be an SSH host), and the worktree goes beside the main checkout as `<repo>.<branch>`. Only git is needed on the remote.
- `⇧⌘L` lists the worktrees of the focused pane's repository in a split below the pane, on the pane's own machine. Type to search, a number to open one as a session, or `delete <number>` to delete one. Deletion protects the main checkout and detached commits without a branch or tag. Changed, untracked or ignored files require typing `DELETE`. If the folder has no worktrees, the split says so. A remote host needs `bash`, `git`, `jq` and the `rex` CLI; the script is sent inline, so nothing else is installed there.

The helper `raptor-worktrees.sh` ships beside `init.lua`.

## Development

```sh
git clone https://github.com/alienxp03/raptor ~/.config/rex/raptor
cd ~/.config/rex/raptor && make install
make test
make test-macos
```

On macOS, `make install` installs the CLI/backend and Rex plugin. To refresh the synthetic screenshots, run `scripts/capture-showcase.sh`.

[MIT License](LICENSE)
