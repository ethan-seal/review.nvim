# review.nvim

A lightweight code review system for Neovim using signs and a Telescope picker. You can use it to annotate files or git diffs in neovim with comments of varying type and export them for an AI agent (see screencast below). Review commands never touch your quickfix or location lists.

## Comparison to other tools

This tool was inspired by:

- [tuicr](https://github.com/agavra/tuicr/), in particular the different comment types and report structure. Many thanks for that. It has a great interface but I wanted something integrated into my editor (keeping LSPs etc), and also a solution that allows me to review entire files and not diffs.
- [Review.nvim](https://github.com/georgeguimaraes/review.nvim), a nice nvim version of tuicr. I wanted a lighter weight solution that also works for reviewing non-diff files.I therefore decided to use the quickfix mechanics and the sign column for this plugin.

## Screencast

[Screencast From 2026-02-13 17-53-29.webm](https://github.com/user-attachments/assets/4e22c039-0efe-4e6f-856c-ac8cc03a5c11)


## Features

- **Six default comment types**: ISSUE, SUGGESTION, NOTE, PRAISE, QUESTION, INSIGHT
- **Customizable comment types**: Add your own or replace defaults entirely
- **Visual gutter signs**: See review comments at a glance
- **Comments follow the code**: When a file changes, comments move with their lines; a comment whose code changed is marked outdated
- **Diff buffer support**: Works also on diffbuffers
- **Export to markdown**: Share reviews with formatted output
- **Persistent storage**: Every change is saved immediately and reloaded on startup
- **Navigation**: Step through comments with `]r`/`[r`, or pick one in Telescope

## Installation

Requires Neovim 0.10 or later.

### lazy.nvim

```lua
{
  'ethan-seal/review.nvim',
  config = function()
    require('review').setup()
  end,
}
```

### packer.nvim

```lua
use {
  'ethan-seal/review.nvim',
  config = function()
    require('review').setup()
  end,
}
```

## Quick Start

1. Open a file to review
2. Press `<leader>ci` to add an ISSUE comment (or `cs`/`cn`/`cp`/`cq`/`ck` for other types)
3. Type your comment text in the float that opens (it can have several lines). `<CR>` or `:w` adds the comment, `+`/`-` change its type, and `q` or `<Esc>` closes it without adding. You can leave the float with `<C-w>p` to read or change the code and come back: the comment points at the lines as they were when you started it. Closing it with text in it keeps that text: it is put in register `"`, and the next comment on the same lines starts with it.
4. Press `<leader>cm` to edit the comment under the cursor (text and type)
5. Use `]r` and `[r` to navigate between comments
6. Press `<leader>ce` to export the review to markdown

### Comment Type Cycling

For faster workflow, use the cycling feature:
1. Press `+` to cycle through comment types (or `-` to go backwards)
2. Press `<leader>ca` to add a comment with the current type

The current comment type is shown in the status message.

### Running Tests

To run the test suite:

```bash
scripts/test.sh
```

This runs `nvim --headless --clean -c 'lua dofile("test/run.lua")' -c 'qall'` with a throwaway data home and working directory, so your own config, installed plugins and real reviews are never involved. Pass test files to run only those (`scripts/test.sh test/test_migrate.lua`); running a test file directly with `nvim` is refused. See [test/README.md](test/README.md) for details.

The tests will:
- Verify all comment types work correctly
- Check sign placement and parsing
- Test add/delete functionality
- Validate persistence (save/load)

**Note**: The test output includes a "Plugin version check" line confirming the current plugin version is being tested.

## Configuration

All options are optional. Here's the full configuration with defaults:

```lua
require('review').setup({
  -- Per-project storage directory: nil (the default below), a string, or
  -- function(root) -> string. See "Where reviews are stored".
  storage_dir = nil,

  -- The review journal: seal a segment once it grows past this many bytes.
  -- See "Where reviews are stored". (log_max_bytes is the deprecated name
  -- of segment_max_bytes; log_retention_days is ignored.)
  segment_max_bytes = 4 * 1024 * 1024,

  -- Export filename (nil = clipboard only)
  export_file = nil,

  -- Deprecated, does nothing: comments now follow the file when it
  -- changes on disk (setting it to true shows a one-time notice)
  prompt_on_file_change = false,

  -- Comment types: replaces all defaults if provided (see Custom comment types)
  -- comment_types = { ... },

  -- Additional comment types: merged with defaults
  -- additional_comment_types = { ... },

  -- Signs, keyed by type name and <type>_continuation
  -- Generated from comment_types; a non-empty table replaces them all
  -- signs = { issue = { text = '!', texthl = 'DiagnosticError' },
  --           issue_continuation = { text = '│', texthl = 'DiagnosticError' }, ... },

  -- Markdown export
  export = {
    header = '# Code Review\n\n',
    -- Generated from comment_types unless set (set '' to leave it out)
    -- type_legend = 'Comment types: ISSUE (Problems to fix), ...\n',
    -- string.format pattern for each comment, given 4 values in this order:
    -- index (number), TYPE, file:line or file:start-end, comment text
    item_format = '%d. **[%s]** `%s` - %s',
  },

  -- Keymaps (set one to false to disable it, or keymaps = false for none)
  -- Default type keymaps: add_issue <leader>ci, add_suggestion <leader>cs,
  --   add_note <leader>cn, add_praise <leader>cp, add_question <leader>cq,
  --   add_insight <leader>ck
  keymaps = {
    -- Comment type cycling
    add_comment_cycle = '<leader>ca',  -- Add comment with current cycle type
    cycle_next = '+',                  -- Cycle to next type
    cycle_previous = '-',              -- Cycle to previous type

    delete_comment = '<leader>cd',  -- Delete the comment at cursor (pick one when several), or all in the selection
    view = '<leader>cv',
    edit = '<leader>cm',  -- Edit the text and type of the comment at cursor in a float
    approve = '<leader>cA',  -- Approve or unapprove the comment at cursor (:ReviewApprove)
    reply = false,  -- Reply to the comment at cursor (:ReviewReply)
    export = '<leader>ce',
    clear = '<leader>cc',
    summary = '<leader>cS',
    load = '<leader>cr',
    open_list = '<leader>co',
    cycle_preview = '<C-s>',  -- In :ReviewList (insert and normal mode): cycle the preview
    next_comment = ']r',
    prev_comment = '[r',
    goto_real_file = '<leader>cg',
    reanchor = false,  -- :ReviewReanchor (not mapped by default)
    fix = false,  -- :ReviewFix (not mapped by default)
  },
})
```

### Where reviews are stored

Each project has its own review, kept as an append-only event journal, `events/`, inside a per-project storage directory. By default, in a git repo, that is `.review/` at the repo's toplevel:

```
.review/
  events/       the journal (tracked), with .gitattributes: *.jsonl merge=union
  snapshots/    copies of the commented files (tracked)
  local/        everything else (locks, temp files);
                its .gitignore is `*`, so it is never tracked
```

Commit `events/` and `snapshots/` with the code, and the review travels with the branch:

- **Comments follow the checked-out branch.** After `git checkout` or `git switch`, the review is that commit's journal; a running Neovim picks it up on its next sync.
- **Branches merge.** Segments are only appended to, so two branches' comments merge as the union of their lines. That includes branches that each sealed a segment (started a new one past `segment_max_bytes`) on their own: git's union driver merges the two new segment files too.
- **A moved, renamed or cloned repo keeps its review**: no `qfr.lua adopt` needed.
- **Uncommitted comments go with other uncommitted changes**: `git reset --hard` and `git checkout -- .` discard them, and `git stash` takes them along (until `git stash pop`).
- **No comments on git-ignored files.** `snapshots/` holds a copy of every file you comment on and is tracked, so a comment on `.env` would put it in git history. A review in the repo refuses such comments with a warning (and the Lua API returns `false`); git's own excludes count, global ones included, and when git cannot answer the comment is refused too. Comments already on such a file stay. A file outside the repo is not in the repo's review at all: it has its own, below.

The plugin never writes the repo's own `.gitignore` or `.gitattributes`; the two marker files above are created once and never rewritten.

A file outside any git worktree keeps its review in the Neovim data directory, grouped by the file's parent folder (symlinks resolved), wherever Neovim was started. The storage directory is:

```
stdpath('data')/review/<basename(parent folder)>-<first 12 hex chars of sha256(parent folder)>/
```

e.g. `~/.local/share/nvim/review/my-app-3f9a1c0b7d2e/events/000001.jsonl`, readable in a file browser, with `snapshots/` and the lock next to `events/`. Files in the same folder share a review; a subfolder has its own, and two folders with the same name keep separate reviews. This holds from a git working directory too: a file outside the repo is commented in its parent folder's review, and the repo's review is left alone. Comments made there by an earlier version are in the journal of the directory Neovim was started in; they are not moved. Read them with `qfr.lua export` run from that original working directory, if it still selects that journal.

**Restart every Neovim after updating.** A review's lock is now put in place with the pid of its holder already inside, and a lock that records none is cleared at once. Where flock is unavailable, a Neovim still running an older version can have its lock cleared by a newer one in the instant between the older version's making the lock and writing its pid, letting two Neovims write.

**Reviews from before the move into the repo.** Earlier versions kept a git repo's review in that stdpath directory too. It is not moved, copied or deleted: the first time you open the project you get one warning naming it and its comment count, with the command that brings it over: `nvim --clean -l <plugin>/scripts/qfr.lua adopt <that dir>` (both paths shell-quoted), to paste into a shell at the project root. Run it before adding a comment in the project (once the in-repo review has a comment, adopt refuses). A directory there that only has a `comments.json` (from before the journal) holds no review: you get no warning, and adopt and `adopt-stdpath.lua` skip it. To adopt every git project's old review at once, run `nvim --clean -l scripts/adopt-stdpath.lua [--dry-run] [search dir ...]` from the plugin checkout: it finds each old dir's project under the search dirs (default `$HOME`, six levels deep) and runs the adopt in it, skipping projects outside git and repos that already have a review. The storage directory must be on a local filesystem: the journal relies on `flock(2)` and hard links. After updating the plugin, restart every running Neovim, so that no older version keeps writing next to it. On a filesystem that refuses `flock`, the plugin warns once and falls back to a lock directory.

**Reviews from before the rename.** The plugin was called quickfix-review.nvim, and kept reviews in `.quickfix-review/` and `stdpath('data')/quickfix-review/`. It never reads those names. Close every Neovim, then run `nvim --clean -l scripts/rename-storage.lua [--dry-run] [search dir ...]` from the plugin checkout: it moves `stdpath('data')/quickfix-review/` to `stdpath('data')/review/` and every `.quickfix-review/` under the search dirs (default `$HOME`, six levels deep) to `.review/`, with `git mv` (staged, not committed) when the old directory has tracked files. It lists the lines of each repo's `.gitignore` and `.gitattributes` that still name `.quickfix-review`, for you to update.

- **The journal**: `events/000001.jsonl`, `events/000002.jsonl`, ... (segments), one JSON object per line. Each segment starts with a header; every later line is an event (`add`, `delete`, `clear`, `restore`, `import`, ...), and the review is every segment's events replayed in order. Only the highest-numbered segment is written, and only appended to, in a single write under a lock, so several Neovims can share a review and no change can overwrite another. Once it grows past `segment_max_bytes` (4 MiB by default) it is sealed: the next segment is started, and the sealed one is never written again. Segments are never renamed, rewritten or deleted, so the whole history is kept: `:ReviewHistory` reads across them. A line that can't be read is skipped with a warning naming its line number. A segment written by a newer version of the plugin is refused with an ERROR and left unmodified, rather than shown empty.
- **No checkpoints.** Every load replays the whole journal. Versions before this one also wrote `checkpoints/` (in a repo, `local/checkpoints/`; with `storage_file`, `<storage_file>.checkpoints/`), caches of the replayed review. This version never reads, writes or deletes them; you may delete them. The `checkpoint_every` and `checkpoint_keep` options are ignored, with a warning.
- **Reviews from v2 (`log.jsonl`)**: no longer read. A review kept in `log.jsonl` (with rotated `log.<unix ms>.jsonl` and `state.json`) by a version before the journal must be opened once with a version that still migrates it (up to commit 2b05db0) before upgrading.

- **Project root**: the git toplevel of Neovim's global working directory, or that directory itself outside git (symlinks resolved). Each git worktree has its own toplevel, so each worktree gets its own review.
- **Switching projects**: after `:cd` into another project (or when `'autochdir'` changes directory), the review is re-read from that project's directory and the signs and an open `:ReviewTrash` picker follow (an open `:ReviewList` stays on the review it opened on, see below). If that project's review can't be read, its comments are hidden and it is not modified until the file is fixed. `:lcd` and `:tcd` don't switch projects. The root is looked up once per directory per session, so running `git init` in an open directory takes effect after a restart. Only a definite answer from git is kept: if `git rev-parse` fails or times out, you get a warning, the last root git gave for that directory (else the directory itself) is used meanwhile, and git is asked again a few seconds later.
- **A file's review is its worktree's**: a comment on a file in a git worktree is saved in that worktree's `.review/` (events and snapshot), wherever Neovim was started, and a file's signs, `:ReviewView`, `:ReviewEdit`, `:ReviewReply`, `:ReviewApprove`, `:ReviewFix`, `:ReviewDelete`, `:ReviewReanchor` and `:ReviewAdd*` use that review, so two repos open side by side each keep their own comments, and a file keeps its sign after `:cd` elsewhere. The review is chosen when the action starts, so a comment editor opened on one repo's file saves there even if you enter another repo's before saving it, and a save (`:w`) re-anchors the saved file's comments in that file's own review. A comment on a file git ignores is refused from anywhere, with the warning `review: not adding a comment on <path>: git ignores it, ...`. If git gives no answer for the file (a timeout), the file's review is unknown and nothing is guessed: a file action warns `review: could not determine the review for <path>; try again when Git responds` and writes nothing, and signs and saves skip the file until git answers.
- **One-shot commands use the invoking file's review**: `:ReviewSummary`, `:ReviewExport`, `:ReviewClear`, `:ReviewLoad`, `:ReviewHistory`, `:ReviewRestore`, the next/previous comment keys, `:ReviewHistory` and `:ReviewRestore` ID completion, and their Lua functions (`summary()`, `summary_data()`, `export_review()`, `clear_review()`, `load_review()`, `history()`, `history_rows()`, `restore_comment()`, `jump_comment()`, `complete_ids()`, `complete_trash_ids()`) read or change one review: the one of the file in the current buffer, matching its signs, so `:ReviewClear!` run in a file of repo A clears A's review and leaves the working directory's review alone. From a buffer with no file they use the working directory's review. The review is chosen before any question (`:ReviewClear` asks first) is asked. If git gives no answer for the file, the command warns `review: could not determine the review for <path>; try again when Git responds` and does nothing. An open `:ReviewTrash` picker, `comments()`, and `qfr.lua` keep using the working directory's review, and so does the picker's restore (Enter in `:ReviewTrash`).
- **`:ReviewList` stays on the review it opened on**: the picker lists, previews, deletes and edits the comments of the review of the file in the current buffer (the working directory's review from a buffer with no file), chosen when it opens, and keeps that review until you close it, so `:cd` into another project or switching to another repo's file with the picker open does not change what it lists or acts on. While it is open it refreshes only when that review changes (here or in another Neovim, seen when Neovim is focused again or idle), never for another review's changes. Reopen it to see another review. With `storage_file` or `storage_dir` set there is one review, the working directory's.
- **What still follows the working directory**: the trash picker (`:ReviewTrash`), `comments()` and `qfr.lua`, and every review with `storage_file` or `storage_dir` set, which use the review `Project root` and `Switching projects` above describe. A file in no git worktree has the review of its parent folder instead (see above), whatever the working directory; the cwd's review is that review only when the file's folder is the cwd's project root. Comments made on a repo's file from outside the repo by an earlier version are in the journal of the directory Neovim was started in; they are not moved. Read them with `qfr.lua export` run from that original working directory, if it still selects that journal.
- **A git submodule is its own worktree**: a file inside a submodule has the submodule's `.review/`, not the superproject's, so comments made on it from the superproject by an earlier version no longer show on it (they stay in the superproject's journal; read them as above), and a new comment there makes the submodule's working tree dirty unless `.review/` is ignored or committed in it.
- **`storage_dir`**: a function receives the resolved root and returns the directory to use; a string is used as-is, so every project shares it.
- **Repo-relative paths**: in the default per-project directory (in the repo or in stdpath), a comment on a file inside the project root is logged with its path relative to the root (`src/app.lua`), and read back against the current root, never the working directory; a file outside the root keeps its absolute path. Comments logged by earlier versions keep their absolute paths and load as before. `comments()` always returns absolute paths. With `storage_file` or `storage_dir` set, paths stay absolute, since one directory can hold several projects. An older version of the plugin reads a relative path against the working directory, so after a downgrade those comments only show up when Neovim is started at the project root.
- **Moved, renamed or cloned projects (`qfr.lua adopt`)**: a git repo's review is in the repo and moves with it. Outside git, the storage directory is named after the folder's real path, so after `mv ~/src/app ~/work/app` (or in a clone or another worktree) the folder starts with an empty review, and the old one is still in the old directory. Run `nvim --clean -l /path/to/review.nvim/scripts/qfr.lua adopt <old storage dir>` from the project root, e.g. `... adopt ~/.local/share/nvim/review/app-3f9a1c0b7d2e`, to copy it over: the event segments and snapshots are copied (never hard-linked), and the old directory is only read. The current project must not have a review of its own yet. That means no segment in its directory, even for a review that was cleared; a review whose journal holds only historical imports (from the one-time import of legacy review files) and no later comment changes counts as empty and is replaced; one whose imported comments were later cleared or deleted is refused. A comment logged before relative paths existed names the old absolute path. Adopting remaps such paths under the old root to the same place under the current root, when the old root can be confirmed from the old directory's name (its `<name>-<hash>`). That fails for a directory made with a custom `storage_dir`, and for comments logged through a symlinked path. Those comments keep showing at the old location. The logged records are never rewritten, so an older version of the plugin shows them at the old location too.

**Older review files are no longer imported.** Earlier versions kept the review in `comments.json` in the storage directory, and older ones kept every project's comments in one file, `stdpath('data')/quickfix-review.json`; a project with no journal yet had its comments imported from those files into a new journal. This version never reads, moves or changes them (nor a `comments.json.pre-log.bak` or `quickfix-review.json.pre-log.bak` left by a migration), so a project whose comments are only there opens with an empty review. Comments that an earlier version imported into a journal (an `import` event) no longer load either, nor appear in the trash or in a review opened after `qfr.lua adopt`: the import is historical, kept in `events/` and shown by `:ReviewHistory`, but skipped when the journal is replayed. Comments saved through ordinary adds load as before.

**`storage_file` (deprecated).** If you set `storage_file`, one review is used for every project, as before: no storage directory and no switching on `:cd`. Its journal sits next to the path you give: `<storage_file>.events/` (plus a `<storage_file>.journal.lock` lock file); a file at that path itself is never read or changed. If you copied the old "full configuration" example, remove its `storage_file` line to get per-project reviews.

### Using a review from outside Neovim

Tools outside Neovim (a review exporter, an agent answering the comments) should not read or write the journal themselves. They run the plugin headless instead, from inside the project (in a git repo, the review it reads is `.review/events/` there, the same one Neovim uses):

```bash
nvim --clean -l /path/to/review.nvim/scripts/qfr.lua export
nvim --clean -l /path/to/review.nvim/scripts/qfr.lua approved
nvim --clean -l /path/to/review.nvim/scripts/qfr.lua respond <id> '<text>'
nvim --clean -l /path/to/review.nvim/scripts/qfr.lua fixes <id>
nvim --clean -l /path/to/review.nvim/scripts/qfr.lua clear
nvim --clean -l /path/to/review.nvim/scripts/qfr.lua clear <id>...
nvim --clean -l /path/to/review.nvim/scripts/qfr.lua adopt <dir>
nvim --clean -l /path/to/review.nvim/scripts/qfr.lua roots
```

- `export` prints the review's comments to stdout as one JSON array: `id`, `filename` (absolute), `kind`, `body`, `response` (the agent's newest answer, absent until there is one), `replies`, `approved` (`true` or `false`) and the lines it is displayed at now, `lnum` and `end_lnum` (followed through edits to the file, as in the picker). `replies` is the comment's turns, oldest first (`[]` when it has none), each `{ author, kind, text, ts }`: `author` is `agent` or `user`, `kind` is `reply`, `approve` or `unapprove`, and `ts` is the time in milliseconds. `text` is absent for an approve or unapprove without text, and `ts` for an answer stored before turns were kept.

  A comment with no file or no valid line (only one written by hand, by a tool or by an older version; Neovim never writes one) is listed after the others with `lnum` and `end_lnum` `null`, and `filename` `null` when it has none; `:ReviewExport` shows `(no location)` for it. It has no quickfix entry, sign or jump, and `respond`, `approve` and edits still refuse it.
- `approved` prints, in the same shape, only the comments that are approved now (`[]` when none): those whose last turn is the reviewer's approval.
- `respond <id> <text>` answers the comment: it adds an agent turn, keeping every earlier one, and ends an approval. `response` in `export` is then this text.
- `fixes <id>` prints the commits that fix the comment as one JSON array, newest first (`[]` when there are none): each `{ sha, subject, ids }`, with `ids` every comment id the commit names. A fix commit is one reachable from `HEAD` whose `Review-Comment` trailers name the comment, made near the comment: within a week of it either way, or among the 1000 commits on either side of it, whichever reaches further.
- `clear` removes every comment, as `:ReviewClear` does.
- `clear <id>...` removes only the listed comments, together in one clear, so `:ReviewRestore` restores them together. If any id is unknown or already removed, nothing is cleared, stderr names every such id, and it exits 1.
- `adopt <dir>` copies the review in `<dir>` into this project, which must have none yet; the message is on stderr.
- `roots` prints the projects that hold a review in their repo, as one JSON array sorted by `root` (`[]` when there are none): each `{ root, dir, last_seen }`, with `dir` the review's directory (`<root>/.review`). It takes no arguments. The list is `roots.json` in `stdpath('data')/review/` (e.g. `~/.local/share/nvim/review/roots.json`), shared by every Neovim on the machine: a repo is added, or its `last_seen` (Unix time in seconds) refreshed, on the first change to its review in a Neovim session. It names roots only: no comments, and not a review kept outside a repo (those are the directories beside it). A repo whose review is only read, never changed, is not listed. `roots` leaves out an entry whose `dir` is gone but never removes it from the file. If `roots.json` can't be written, the change to the review is made as usual and you get one warning per session.

A fix commit names each comment it answers in a `Review-Comment: <id>` trailer, in the last paragraph of its message (where git reads trailers), one per id (what `git commit --trailer 'Review-Comment: <id>'` writes, repeated per id):

```
Fix the off-by-one in segment rollover

Review-Comment: 3f9a1c0e5b7d2a48
Review-Comment: 9c2e77a01b4d6f13
```

Several ids on one line, separated by commas or spaces, are also accepted:

```
Review-Comment: 3f9a1c0e5b7d2a48, 9c2e77a01b4d6f13
```

An agent working through a review:

1. answers each comment with `respond <id> '<what it proposes>'`; an answer that needs approval ends with a `Recommendation: …` paragraph or an `Approve this?` / `Should I …?` question, which `:ReviewSummary` counts as awaiting approval;
2. waits for the reviewer, who reads the answers in Neovim and approves the ones to act on with `:ReviewApprove`;
3. fixes what `approved` lists;
4. commits each fix with one `Review-Comment: <id>` trailer per comment it answers, in the last paragraph of the message;
5. reports each with `respond <id> 'Done: <what changed>'`, which ends the approval, so the comment leaves `approved`.

The review is the one for the working directory's project, found and locked as an interactive Neovim finds and locks it. A running Neovim shows a change on its next sync (focus or `CursorHold`). Only results go to stdout; messages (such as warnings) go to stderr. Exit codes: 0 on success, 1 on failure (such as an unknown id), 2 on a usage error. `--clean` keeps your config out, so `setup()` is never called and the default `storage_dir` is used: with a custom `storage_dir` or `storage_file`, these commands see a different review than your Neovim does.

### Replies and approval

A comment holds a conversation: every answer an agent gives (see `respond` in [Using a review from outside Neovim](#using-a-review-from-outside-neovim)) and every reply or approval of yours is kept as a turn, in order. The comment float (`:ReviewView`) and the markdown export show one line per turn, after the comment's text (the export joins them to it with ` | `):

- `Agent: <text>` for an agent's answer
- `You: <text>` for a reply of yours
- `You: approved` when you approved the agent's last answer
- `You: approval withdrawn` when you took the approval back

The last two end `: <text>` when the turn has text. The picker row shows only the first line of the newest answer, as ` | Response: <first line>`.

`:ReviewApprove` (`<leader>cA`) approves the agent's last answer to the comment at the cursor, or takes the approval back when the comment is approved. A comment is approved exactly while its last turn is your approval, so a new answer ends it. There is nothing to approve until the agent has answered; once it has, you can take the approval back and approve again without a new answer. Approving also needs the comment opened, in the `:ReviewView` float or the `:ReviewList` preview, since its thread or its code last changed: `:ReviewApprove` says `open the comment (:ReviewView) to read it before approving` for one you have not opened since Neovim started, and `the comment changed since you opened it; open it again to approve` for one that changed afterwards (a new answer, or an edit of its code). Your own approval or withdrawal keeps the comment opened, and taking the approval back needs no opening. This is remembered in memory only, so after a restart comments must be opened again. An approved comment gets:

- the `ReviewApproved` sign highlight (linked to `DiagnosticOk` unless you define it) on lines where every comment is approved; `ReviewOutdated` takes precedence
- `[approved] ` in front of its picker row (after `[outdated] `, if it is outdated too)
- ` (approved)` after its location in the export (after ` (outdated)`)

`:ReviewReply [text]` (no default key; set `keymaps.reply`) adds a reply of yours to the comment at the cursor, typed in the same float as `:ReviewEdit` (`<CR>` or `:w` saves, `q` or `<Esc>` cancels, and a reply can have several lines); with `text` it is saved at once and no float opens. When several comments cover the line you pick one. The reply is shown as `You: <text>`, and a reply to an approved comment ends the approval.

`:ReviewHistory` shows each turn as a `reply` row ending `<author> <kind>` (such as `agent reply` or `user approve`), plus `: <text>` (cut short) when it has text.

### When the code changes

Each comment remembers the version of the file it was written against (a snapshot in `snapshots/` in the storage directory). When the file changes, the snapshot is diffed against the file as it is now and the comment moves with its lines. This happens when a file is read or reloaded after changing on disk, as you edit it, and, for a file that isn't open, when it is read for the picker, export or a jump. The new position is kept in memory only until you save the file: on `:w`, every comment in it that is current or shifted is re-anchored to the saved content (one `update` event per comment whose anchor changed), so it reopens where it is now. Unsaved edits (`:q!`, `:e!`) never change a stored anchor, and outdated comments keep theirs. Diff buffers (fugitive, diffview, gitsigns, codediff) show an old revision and never move a comment. A diff buffer shows a comment's signs at its original lines when the buffer holds exactly the revision the comment was written against, and none otherwise. Saving the working file re-anchors the comment, so after that a buffer holding the older revision no longer shows it.

A comment is **outdated** when one of its lines was changed or deleted, a line was inserted inside its range, or its file or snapshot is missing. It stays where its code was (a deleted range collapses to the line before it). Outdated comments get:

- the `ReviewOutdated` sign highlight (linked to `DiagnosticWarn` unless you define it)
- `[outdated] ` in front of their picker row
- "outdated — code changed since comment" at the top of the comment float
- ` (outdated)` after their location in the export

Lines added or removed next to a range don't make it outdated, and neither do CRLF line endings or a missing final newline. Files not in UTF-8, and CR-only files read with `fileformat=mac`, are compared as raw bytes while not loaded, so a comment on them can show as outdated until the file is opened. While a file is open, a comment whose whole range you delete becomes outdated at once; other edits inside a range are checked when you save the file or it is next read from disk. Comments made before snapshots existed stay at their saved line and are never marked outdated; saving their file gives them a snapshot.

To accept an outdated comment's new position, put the cursor on it and run `:ReviewReanchor` (or map `keymaps.reanchor`): it is re-anchored to the buffer's lines as they are now (unsaved edits included, as when adding a comment) and is current again.

### Multiple signs per line

To display multiple comment signs side by side (when a line has multiple comments), configure your signcolumn:

```lua
vim.opt.signcolumn = "yes:2"  -- Reserve 2 columns for signs
```

### Custom comment types

To **add** types while keeping defaults, use `additional_comment_types`:

```lua
require('review').setup({
  additional_comment_types = {
    security = { sign = '🔒', highlight = 'DiagnosticError', description = 'Security concern' },
    perf = { sign = '⚡', highlight = 'DiagnosticWarn', description = 'Performance issue' },
  },
  keymaps = {
    add_security = '<leader>cx',
    add_perf = '<leader>cf',
  },
})
```

To **replace** defaults entirely, use `comment_types`:

```lua
require('review').setup({
  comment_types = {
    bug = { sign = '🐛', highlight = 'DiagnosticError', description = 'Bug' },
    idea = { sign = '💡', highlight = 'DiagnosticInfo', description = 'Idea' },
  },
  keymaps = {
    add_bug = '<leader>cb',
    add_idea = '<leader>ci',
  },
})
```

Signs and continuation signs are auto-generated. The `description` field is shown during type cycling and in the export legend. Types are listed (when cycling, in the summary and in the legend) in the default order issue, suggestion, note, praise, question, insight, followed by any other types sorted by name.

`comment_types` must be a non-empty table; anything else is ignored with a warning and the default types are used. A list of names (`comment_types = { 'bug', 'issue' }`) also works: a default type's name gets its default config, any other name a generic one. In `additional_comment_types`, `name = false` removes that type (`additional_comment_types = { praise = false }`).

A keymap value must be a key sequence (a non-empty string) or `false`; any other value (`true`, `''`) warns and leaves that map unset.

### Export format

`export.item_format` is a `string.format` pattern applied to each comment with four values: the index, the TYPE, the location (`file:line` or `file:start-end`) and the comment text. For example:

```lua
require('review').setup({
  export = { item_format = '- [%d] %s at %s: %s' },
})
```

A pattern that doesn't accept those four values falls back to the default with a warning.

## Commands

| Command | Description |
|---------|-------------|
| `:[range]ReviewAdd {type}` | Add a comment of `{type}` (Tab completes the configured types) |
| `:[range]ReviewAddIssue` | Add an ISSUE comment |
| `:[range]ReviewAddSuggestion` | Add a SUGGESTION comment |
| `:[range]ReviewAddNote` | Add a NOTE comment |
| `:[range]ReviewAddPraise` | Add a PRAISE comment |
| `:[range]ReviewAddQuestion` | Add a QUESTION comment |
| `:[range]ReviewAddInsight` | Add an INSIGHT comment |
| `:[range]ReviewDelete` | Delete the comment at the cursor (you pick one when several cover the line), or all comments overlapping the range |
| `:ReviewView` | View comment at cursor |
| `:ReviewEdit` | Edit the text and type of the comment at cursor in a float: `<CR>` or `:w` saves, `q` cancels (changed text is kept in register `"`), `+`/`-` (the cycle keys) change the type; the change shows in `:ReviewHistory` |
| `:ReviewApprove` | Approve the agent's last answer to the comment at cursor, or take the approval back when it is approved (you pick one when several cover the line) |
| `:ReviewExport` | Export to markdown and clipboard |
| `:ReviewClear` | Clear all comments (asks first; `:ReviewClear!` doesn't) |
| `:ReviewList` | List the review comments in a Telescope picker (also `<leader>co`, which now needs Telescope) |
| `:ReviewTrash` | Browse deleted and cleared comments, newest first, in a Telescope picker titled "Review trash"; `<CR>` restores the selected one and keeps the picker open |
| `:ReviewRestore [id]` | Restore a deleted comment; with no id, the last one deleted, or every comment of the last `:ReviewClear` (asks first) |
| `:ReviewHistory [id]` | Show the logged history of one comment, or the last 50 events |
| `:ReviewReanchor` | Accept the current lines of the outdated comment at cursor: re-anchor it there, no longer outdated |
| `:ReviewFix` | Open the fix commit of the comment at cursor (the commit whose `Review-Comment: <id>` trailer names it) as `git show` output in a split (you pick one when several commits or comments match) |
| `:ReviewLoad` | Replay the review's journal from disk; your quickfix and location lists are left as they are |
| `:ReviewSummary` | Show comment counts by type, then how many comments are approved out of those approved or awaiting approval |
| `:ReviewGoto` | Jump to real file from diff |

With a range (`:3,5ReviewAddNote`, or `:'<,'>` from visual mode) a comment covers those lines; without one, the current line. `setup()` makes a `:ReviewAdd<Type>` command for every configured comment type, custom ones included, CamelCased from the type name (`nit` gives `:ReviewAddNit`, `needs_work` gives `:ReviewAddNeedsWork`). Type names are lowercased at setup (with a warning), so `Bug` becomes `bug` and gets `:ReviewAddBug`. Only type names of lowercase letters, digits and `_` get one; any other name (such as `needs-work`) warns and is reachable through `:ReviewAdd {type}`. A type left out of the config (for example when `comment_types` replaces the defaults) loses its command.

### Telescope picker

`:ReviewList`, `<leader>co` and `require('review').pick()` list the review comments in [Telescope](https://github.com/nvim-telescope/telescope.nvim), each with its review-list text. The preview shows where the comment is, its whole thread (body and every reply, wrapped to the preview width) and, under it, the code it covers with five lines either side, numbered and syntax-highlighted. `keymaps.cycle_preview` (`<C-s>`, in insert and normal mode) cycles the preview through three views: comment and code, the whole file at the comment's lines (Telescope's "Grep Preview"), and the comment alone. The selection and prompt stay as they are. `<CR>` opens the comment where it is now, as `]r` would, in the real file; no quickfix list is created, switched or reordered. Telescope's split and tab selections keep Telescope's own behaviour. In normal mode, `dd` and `keymaps.delete_comment` (`<leader>cd`) delete the selected comment and keep the picker open on the next row; `keymaps.edit` (`<leader>cm`) closes the picker and edits the selected comment. A comment another Neovim already removed reports `Comment no longer exists`. Without Telescope it warns once and opens nothing.

Each word in the prompt must appear exactly as typed (never as letters spread apart), anywhere in the comment's whole thread: every body line and every reply, yours and the agent's, not only the row text. Words can come in any order, and case is ignored unless the word has a capital letter. Matching rows keep the list's order. The words are highlighted in the rows and in the thread the preview shows. A prompt word `key:value` filters instead, case-insensitively: `type:bug` keeps comments whose type starts with `bug`, `is:approved`, `is:open` (not approved) and `is:outdated` keep comments in that state (also by prefix), and `file:src/foo` keeps those whose path relative to the current directory contains `src/foo`. Every filter and every word must match: `type:issue file:api rename`.

```lua
vim.keymap.set('n', '<leader>rb', function() require('review').pick() end)
```

## Documentation

See `:help review` for full documentation.

## License

MIT
