---
# quickfix-review-nvim-njq9
title: Remove journal checkpoints
status: todo
type: task
priority: normal
created_at: 2026-11-19T20:45:17Z
updated_at: 2026-11-21T14:35:34Z
parent: quickfix-review-nvim-m7wa
blocked_by:
    - quickfix-review-nvim-wjw4
---

## Review

**Decision: every load replays the whole journal; the plugin stops writing and reading checkpoints.**

- Checkpoints save a load a few milliseconds at most, as it still reads the whole journal [E1] [E15].
- `:ReviewSave`, its `<leader>cw` mapping and `save_review()` go: every change is already on disk, so they only wrote a checkpoint [E3] [E9].
- Nothing else changes.

| Situation | What you'll see |
|---|---|
| Open, change or quit a review, or grow its journal past `segment_max_bytes`, with or without old checkpoints | The same comments; nothing under `checkpoints/` is created, read, changed or deleted |
| `:ReviewSave` or `<leader>cw` | `E492: Not an editor command: ReviewSave`; `<leader>cw` is unmapped (leader space: a space, then `cw` [E13]) |
| Your config sets `checkpoint_every`, `checkpoint_keep` or `keymaps.save` (even `false`) | One WARN per option, then setup goes on: `quickfix-review: checkpoint_every is ignored: the review no longer keeps checkpoints`, `quickfix-review: keymaps.save is ignored: :ReviewSave was removed` |

**Breaks or can't be undone:** the removed `:ReviewSave`, `<leader>cw` and `save_review()`; ignored options. Old `checkpoints/` dirs stay, untouched by this version (git-ignored in a repo) [E4]. An older version beside it still writes, uses and prunes them, ignoring any that no longer match [E1].

**Follow-ups:** automatic legacy-import removal (quickfix-review-nvim-umdp), unlimited trash (quickfix-review-nvim-t8gw), and filesystem injection for journal simulation (quickfix-review-nvim-xqhy).

**My choices, unconfirmed:** warning once per old option, `keymaps.save = false` included; the `keymaps.save` message; no cleanup command.

**Terms:**
- checkpoint: the replayed review at a journal position, a file in `checkpoints/`. Code: `store/checkpoint.lua`.
- move-on: the reader passing to the next segment. Code: `reader.lua` `move_on_step`.
- stretch: a hashed range the reader read. Code: `R.stretches`.

**Background.** `store/journal.lua` `replay` starts at the newest valid checkpoint [E2]. Checkpoints are written on a seal, after enough new events, on exit and by `:ReviewSave` [E10]. Snapshot GC takes the active segment's refs from a checkpoint [E5].

## The edit

### Commit 1: Pin loads and snapshot GC with leftover checkpoint files

Tests only, green on the tree as it is: see Verify, commit 1.

### Commit 2: Load every review from segment 1

`journal.replay` is a replay from segment 1 through a reader, its `checkpoints` argument gone: `journal.load` stops passing them without `opts.full` [E7], and `reader.new` loses `at` [E2]. The replay records each sealed segment's stat identity at its move-on, which the later git-rewrite check needs now that no checkpoint supplies it.

- `sync.sync_data`'s `opts.full` stays: `:ReviewLoad` and adopt still reload instead of reading the tail [E7].
- Snapshot GC takes the active segment's refs from the whole segment [E5].
- Tests that load a checkpoint go; those of a rewrite under a running Neovim go through a move-on instead.

### Commit 3: Remove :ReviewSave and its mapping

The review has no save step left: every change is on disk as it is made [E9].

- `:ReviewSave`, `save_review()`, `store.save`, the `save` keymap default and its map go.
- `config.setup` warns once when the user's `keymaps` table has `save`, with the message above, and drops it before the keymap check, like `log_retention_days` [E8]; `keymaps = false` warns nothing. The test config's `save = false` goes.
- Tests that call `store.save()` or `save_review()` to get a checkpoint call `journal.flush(true)` until commit 4; the rest drop the call. The `:ReviewSave` checkpoint tests in `test/test_sealing.lua` go.
- `README.md`, `doc/quickfix-review.txt` (command, default keymaps, `save_review()`, checkpoint list), `doc/tags` (rerun `:helptags doc`) and `docs/journal.md` stop naming them.

### Commit 4: Stop writing checkpoints

Delete `store/checkpoint.lua` and every remaining write path [E10]: `write_checkpoint`, `checkpoint_due`, `flush`, the `since` counts, the write after a seal and in `mutate_at`.

- The `VimLeavePre` autocommand goes: its flush was all it did, and quickfix-review-nvim-wjw4 adds nothing to it.
- `reader.prefix` goes [E11], so the stretch list grows by one per read with new lines until the next move-on. A move-on keeps its stretch check and records only the sealed segment's stat identity (`file.stat_id`): its size and hash had no other reader [E6]; `test/test_reader.lua` `where` compares sealed segments by `id` instead.
- `reduce.load_state`, `persisted` and `STATE_VERSION` go [E12], as do the location's `checkpoints` path and `store.checkpoints_dir`, with the tests using them. Comments elsewhere that name checkpoints are reworded.

### Commit 5: Retire the checkpoint options and docs

- `config.setup` drops both defaults and their positive-number check (`segment_max_bytes` keeps it), and warns as above, like `log_retention_days` [E8].
- The `:ReviewLoad` description, `README.md`, `doc/quickfix-review.txt`, and `docs/journal.md` (title, Checkpoints, Checkpoint GC, As implemented): no checkpoints, and old `checkpoints/` dirs may be deleted.

## Verify

### Tests

```sh
scripts/test.sh test/test_sealing.lua test/test_persistence.lua test/test_snapshots.lua test/test_config.lua
```
→ exit 0

```sh
scripts/test.sh
```
→ exit 0

- [ ] (commit 1) Leftover files: a review whose checkpoints dir holds a valid, a stale-`state_v` and a corrupt checkpoint and a `*.tmp.<pid>` file, over two segments → the same comments as with that dir deleted.
- [ ] (commit 1) GC: a snapshot named only before the newest checkpoint's position in the active segment, and one named after it → both kept.
- [ ] (commit 3) Removed: after setup, `:ReviewSave` → `E492: Not an editor command: ReviewSave`; no plugin map at `<leader>cw`; `save_review` is nil.
- [ ] (commit 3) `keymaps = { save = '<leader>x' }`, and in a fresh Neovim `{ save = false }` → one WARN, with the message above, `<leader>x` unmapped; a second setup warns no more; `keymaps = false` → no WARN.
- [ ] (commit 4) Untouched: adds past 500 events, a seal and a quit, starting from the leftover dir → its names, sizes and mtimes are unchanged; a fresh review has no checkpoints dir.
- [ ] (commit 2) Git rewrites a sealed segment after a load, or before the tail of a segment as it is moved on → the next sync reloads and shows the rewritten comments.
- [ ] (commit 5) `checkpoint_every = 10` and `checkpoint_keep = 3` → one WARN each, with the message above; a second setup warns no more.

### Manual

- Temporarily re-add a checkpoint write after an append: the "Untouched" test fails. Remove it.
- Run the Baseline command on the largest review: the full replay stays within its row, under 10 ms.

### Code review

- `:ReviewSave` is named in the plugin and its docs only in the `keymaps.save` warning:
  ```sh
  rg -l "ReviewSave|save_review|store\.save\(" lua plugin doc README.md docs
  ```
  → prints `lua/quickfix-review/config.lua`
- `checkpoint` appears in `lua/` and `plugin/` only in the deprecation warnings:
  ```sh
  grep -rnil checkpoint lua plugin
  ```
  → prints `lua/quickfix-review/config.lua`
- No load, setup or GC path lists, opens or deletes anything under a checkpoints dir.

## Other steps

- [ ] (commit 3) Drop `"ReviewSave"` from the lazy.nvim `cmd` list in `~/.config/nvim/lua/plugins/editor.lua` [E14] (bare dotfiles repo: nixos skill).

## Do not

- Do not drop a move-on's stretch check with its hash: it is what makes the recorded identity of a sealed segment that of the bytes shown, which the reload after a git rewrite relies on [E6].
- Do not delete or sweep old `checkpoints/` dirs in setup, a load or GC (project `CLAUDE.md`).
- Do not drop `opts.full`: `:ReviewLoad` and `qfr.lua adopt` use it [E7].

---

## Evidence

### Code

**E1.** `lua/quickfix-review/store/checkpoint.lua` `verify`, in order: reads its segment whole; hashes it up to the offset; stats, then hashes, each earlier segment.

**E2.** `lua/quickfix-review/store/journal.lua` `replay` starts `reader.new` at the newest checkpoint `checkpoint.load` accepts, else at segment 1.

**E3.** `lua/quickfix-review/store.lua` `save`: sync; read-only error; no journal, a message; else `journal.flush(true)`, `Review saved to %s (%d comments; checkpoint written)`.

**E4.** `lua/quickfix-review/store/location.lua`: in-repo checkpoints are in `local/checkpoints` (`local/.gitignore` is `*`), else `checkpoints/` or `<file>.checkpoints`.

**E5.** `lua/quickfix-review/store/maintenance.lua` GC `active`: refs are the newest listed checkpoint's and those after it, if it is the active segment's and holds refs; else the whole segment's.

**E6.** `lua/quickfix-review/store/reader.lua`: a move-on checks every stretch, then hashes the sealed segment; `sealed_changed` reads only `id`; only `write_checkpoint` and `test/test_reader.lua` `where` read `size`, `sha`.

**E7.** `lua/quickfix-review/store/sync.lua` `sync_data` skips the tail read with `opts.full`, which `store.reload` and `cli.lua` `adopt` pass; `lua/quickfix-review/store/journal.lua` `load` uses checkpoints only without it.

**E8.** `lua/quickfix-review/config.lua` `setup` drops `log_retention_days`, warning via `notify.once`.

**E9.** `lua/quickfix-review/store/sync.lua` `mutate_at` appends every change with `journal.append`.

### Lists

**E10.** The calls that write a checkpoint in `lua/quickfix-review`.
```sh
rg -n --sort path "\b(write_checkpoint|flush)\(" lua/quickfix-review | grep -v "function M\." | cut -d: -f1,2
```
```expect
lua/quickfix-review/init.lua:449
lua/quickfix-review/store/journal.lua:400
lua/quickfix-review/store/journal.lua:411
lua/quickfix-review/store/sync.lua:176
lua/quickfix-review/store.lua:504
lua/quickfix-review/store.lua:513
```

**E11.** `reader.prefix` has one caller in `lua/quickfix-review`.
```sh
grep -rn "reader.prefix(" lua/quickfix-review
```
→ 1 lines

**E12.** Only `lua/quickfix-review/store/checkpoint.lua` uses `reduce.lua`'s `load_state`, `persisted` or `STATE_VERSION`.
```sh
grep -rlE "load_state|persisted\(|STATE_VERSION" lua/quickfix-review | sort
```
```expect
lua/quickfix-review/reduce.lua
lua/quickfix-review/store/checkpoint.lua
```

### Outside

**E13.** Neovim 0.12.6, 2026-11-19: unmapped, `<leader>cw` (leader space) runs a space, then `cw`.

**E14.** grep, 2026-11-19: outside this repo, only `~/.config/nvim/lua/plugins/editor.lua` names `ReviewSave`; `rv*` and `review-export` do not.

### Baseline

**E15.** Load, 2026-11-19, Neovim 0.12.6: median of 200 `journal.replay` calls, two runs; "Today" with checkpoints.

| Review | Events | Full replay | Today |
|---|---|---|---|
| transmission-transfer, repo | 193 | 2.3 / 3.1 ms | 3.9 / 5.5 ms, stale |
| infra, repo | 46 | 5.3 / 3.1 ms | 3.0 / 2.9 ms, valid |
| server_nix, stdpath | 46 | 3.1 / 3.0 ms | 6.0 / 5.7 ms, stale |


```bash
EV=... CP=... nvim --headless -u NONE -i NONE --cmd 'set rtp^=.' -c 'lua
  local j, uv = require("quickfix-review.store.journal"), vim.uv
  local function med(c) local t = {} for i = 1, 210 do local t0 = uv.hrtime()
    assert(j.replay(os.getenv("EV"), c)) if i > 10 then t[#t+1] = (uv.hrtime() - t0) / 1e6 end end
    table.sort(t) return t[100] end
  print(med(nil), med(os.getenv("CP")))' -c 'qa!'
```
