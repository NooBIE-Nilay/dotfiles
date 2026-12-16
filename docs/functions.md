# Shell functions

`zsh/functions/`, one file per command, loaded by `init.zsh` (sourced from
`.zshrc` after oh-my-zsh, since `compdef` needs its compinit). Ported from a
colleague's fish setup. `init.zsh` parses the files with aliases off, so the
`.zshrc` aliases `cd=z`, `cat=bat` and `ls=eza` never leak into them.

Paths come from two variables in `_helpers.zsh`: `DEV_REPOS` (default
`~/dev/repos`, the main checkouts, kept on main) and `WT_BASE` (default
`~/dev/repos/.worktrees`).

Needs `gh` (logged in), `jq`, `fzf`, `bat`, `tmux`, `lumen` for `prs` Ctrl+D,
and `psql`/`dropdb` for database cleanup.

## Commands

| Command | What |
|---|---|
| `wt` | Git worktrees per PR or branch. See below |
| `prs` | fzf list of open PRs that involve you plus review requests, with CI status and a details pane |
| `openpr <url>` | Clone the repo if missing, then open the PR in its own worktree (`wt -p`) |
| `ghn` | GitHub notifications in fzf, with why you got each one |
| `ghwatch` | One check of GitHub notifications that alerts on mentions, reviews and review requests |
| `ts` | tmux session switcher with a live preview |
| `freeup` | What fills the disk, and cleanup of the parts you pick |
| `notify TITLE [MSG]` | macOS notification |

`wt`, `prs`, `ghn`, `ghwatch`, `ts` and `freeup` have Tab completion. Every
command takes `-h`.

## wt

Every action takes a flag. A bare word is refused, so a typo never creates a branch.

| Usage | What |
|---|---|
| `wt` | Picker of this repo's worktrees. `j`/`k` move, Enter cds, `d` deletes one, `/` searches, `q` quits |
| `wt -l` | List them (`✎` = uncommitted changes) |
| `wt -p 8401` / `wt -p <url>` | Open the PR in `<repo>-pr-8401`. With a URL it works from anywhere |
| `wt -b <branch>` | Existing branch, or a new one from `origin/main`, in `<repo>-<branch-slug>` |
| `wt -c` | Remove worktrees whose PR is merged or closed, after one y/N |
| `wt -c -n` | Only print what `-c` would remove |
| `-A` | Picker, `-l` and `-c` across every repo in `DEV_REPOS` |
| `-S` | Skip setup of a new worktree |

A new worktree gets the main checkout's git-ignored `.env*` files (root and
`playwright-tests/`), then `bin/setup` runs if the repo has one. In
neeto-cal-web that gives the worktree its own Puma port, Redis port and
database names. `.dev_launch.local` is never copied, because `bin/setup`
reserves a fresh port per worktree.

Deleting (picker `d` or `-c`) removes the folder, the branch when it has no
commits beyond `origin/main` (otherwise only a safe `git branch -d`), and the
databases in the worktree's `config/database.yml` that the main checkout
doesn't use. It shows all of that and asks first. It refuses a worktree with
uncommitted changes or with commits that no remote and no PR head has. The
main checkout can't be removed.

## prs

Enter opens the PR in its own worktree with `wt -p`. Ctrl+O checks it out in
`DEV_REPOS/<repo>` with `gh pr checkout` instead, Ctrl+B opens the browser, Ctrl+D runs
`lumen diff --pr`. `-a` shows only yours, `-r` only review requests. Tab
switches the list to `j`/`k`, `/` goes back to typing, Shift+↑/↓ scrolls the
details pane.

## ghn

Unread notifications, `-a` adds read ones. The pane shows the comment or
event behind each notification and what else is new since you last read it.
Space selects, Ctrl+R marks read, Ctrl+X marks done, Enter opens the exact
comment in the browser and marks it read. Cache: `~/.cache/ghn`.

## ghwatch

`ghwatch` runs one check. It alerts when someone else @-mentions you, reviews
your PR or requests your review. Assignments and other activity stay in `ghn`.
GitHub answers 304 when nothing changed, which doesn't count against the rate
limit. The first run only records what's there.

| Usage | What |
|---|---|
| `ghwatch install` | launchd job `local.ghwatch`, every 60 s. Log in `~/Library/Logs/ghwatch.log` |
| `ghwatch uninstall` | Stop and remove that job |
| `ghwatch log [N]` | Last N alerts. `log away` and `log reminder` show what a summary alert covered |
| `ghwatch settings` | Show settings and whether it's active time |
| `ghwatch set k=v …` | `hours=09:30-18:30`, `days=Mon-Fri`, `quiet_hours`, `review_requests`, `reviews_on_my_prs`, `evening_reminder` |

Outside active time alerts are held and shown as one alert when it starts
again. When it ends, one alert lists today's alerts that are still unread.
Settings live in `~/.config/ghwatch/settings.json`.

## freeup

Every mode is a dry run unless you pass `-c`. With `-c` you pick items in fzf
and then confirm with `y`.

| Usage | What |
|---|---|
| `freeup` | Package and browser caches, `node_modules` of repos idle 7+ days or of worktrees whose PR merged, Rails caches, logs over 20 MB, old Claude scratch folders, Ruby/Node versions no repo pins, installers in Downloads |
| `freeup -c` | Rebuildable things go to the Trash, logs are emptied, the rest moves to a check folder for you to delete |
| `freeup --unused [-c]` | Apps not opened in 30 days, Homebrew tools not in your zsh history for 90 days or in `~/dotfiles`, data of uninstalled apps, broken launch agents, old VS Code extension copies, idle projects |
| `freeup --db [-c]` | Postgres databases whose code (`<repo>_<hex>_development`) no checkout or worktree uses. Dropping is permanent |
| `freeup --keep NAME` | Stop suggesting NAME (`~/.config/freeup/ignore`) |

It never touches Desktop, Documents, Movies, Music, Pictures, `*-before` or
`*-after` repos, the check folder, open files or paths in `FREEUP_KEEP`. The
Desktop syncs to iCloud here, so the first `-c` that needs a check folder asks
for one and saves it in `~/.config/freeup/check_dir`. `FREEUP_CHECK_DIR`
overrides it.

## Notifications

`_notify TITLE MESSAGE` in `notify.zsh` is the one place notifications go
out. Inside Rex with a terminal it writes OSC 777, which Rex shows as a macOS
notification that opens the tab when clicked. Inside tmux it wraps the
sequence for passthrough. Otherwise it uses `terminal-notifier` when
installed, else `osascript`.

`notify_long.zsh` adds preexec/precmd hooks. A command that ran for
`NOTIFY_LONG_SECONDS` (default 60) or longer sends ✓ or ✗, the folder and the
time it took. It stays quiet when the terminal app is frontmost and, inside
tmux, the pane is the visible one. It can't tell which tab is showing, so a
command in a background tab of a frontmost terminal doesn't notify.
Interactive programs in `NOTIFY_LONG_SKIP` (nvim, less, ssh, tmux, lazygit,
claude, rex, fzf and others) never notify.
