# Journal v3: permanent events

This doc carries the argument for the storage redesign. The edits are in the
beans that link here: flock locking, the segmented journal
and the `comments.json` migration, reducer indexes, and snapshot refs/GC. Line references are as
of the store split (quickfix-review-nvim-b8r8).

## Goals

1. **Every event is kept forever, byte for byte.** Nothing the plugin does
   deletes or rewrites an event. `:ReviewHistory` can always show the full
   history of every comment.
2. **Sync cost does not grow with history.** A sync reads only the tail
   since the last one; a load replays every event.
3. **Derived data is disposable.** Refs sidecars and in-memory
   indexes can be deleted at any time. The next load rebuilds them from the
   events. They are never the source of truth, so a corrupt or stale one can
   only cost time, never data.
4. **No liveness heuristics in locking.** A lock is released when its holder
   exits, however it exits.

## Why not the old format

The journal replaced an earlier single-log format (v2: one active `log.jsonl`
plus rotated `log.<ms>.jsonl` files, and a `state.json` cache). Support for it
has since been removed. It mixed derived state into the event stream: each
rotation copied a whole-state `checkpoint` event into the new log, and
`state.json` was a second cache of the same state with fragile validation. Its
mkdir lock also needed pid liveness checks.

## Layout

Per review, in the review's storage directory (flat, as below, in a
stdpath('data') dir, a `storage_dir` option's dir or next to `storage_file`):

```
events/
  000001.jsonl          sealed segment
  000001.refs           snapshot hashes referenced by 000001 (derived)
  000002.jsonl          active segment: the only file appended to
snapshots/                    unchanged, content-addressed
journal.lock                  empty file, locked with flock
                              (<storage_file>.journal.lock when storage_file is set)
```

In a git repo the default storage directory is `<root>/.quickfix-review/`,
laid out so that what is tracked is only what other clones need:

```
events/                       tracked
  .gitattributes              `*.jsonl merge=union`
  000001.jsonl ...            segments, as above
snapshots/                    tracked
local/                        untracked
  .gitignore                  `*`: local/ ignores itself
  journal.lock, lock
  refs/000001.refs            the `.refs` sidecars
  gc.stamp
  tmp/                        every temp file (seal, snapshot, adopt staging)
```

No temp file is ever created in `events/` or `snapshots/`, so a crash leaves
nothing there for `git add -A` to pick up; stale temps in `local/tmp/` are
swept like the others. Neither marker file is rewritten once it exists, and
the repo's own `.gitignore` and `.gitattributes` are never touched.

Since segments are only appended to, two branches that each append to the
same active segment merge cleanly with the union driver. That holds when
both branches seal (start segment N+1) independently too: the union driver
also merges the add/add of the two `00000N+1.jsonl` files, keeping both
sides' lines. Their headers name the same journal and segment, so the merged
file holds one header, or two when they differ in key order; a header line
after the first is ignored on replay. Sealed segment N changes on such a
merge, and its `.refs` is rejected by its content hash and rebuilt. A
running Neovim compares each sealed segment's stat identity
(device, inode, size, mtime and ctime, as of the read it checked) on every
sync, and loads the review again when one changed.

Segment names are zero-padded, so sorting by name sorts by position.

## Events

- **Segment header.** Each segment's first line is
  `{"op":"header","v":3,"journal_id":"<16 hex>","seg":N}`. Every segment of a
  journal has the same `journal_id`. It is minted once, at creation. It catches a directory that was wiped and recreated, or segments
  copied in from another review.
- **Event shape.** `op`, `eid`, `ts`, payload, with the reducer's rules.
- **Rebase events.** `{"op":"rebase","from_root":"/old/root",…}` is the one
  event that `qfr.lua adopt` appends. It goes on the end of the copied active
  segment, before the journal is moved into place; segments are never
  rewritten. It records the project root of the adopted review. Reading
  resolves an absolute filename that is strictly under a recorded
  `from_root` (it starts with `from_root .. '/'`) to the same relative path
  under the current root. When several match, the longest wins. Rebases are
  permanent and part of the state (`rebases`), so replay is deterministic. A
  `from_root` already recorded is a no-op. Versions from before rebase events
  skip it as an unknown op, and show those comments at the old path. The
  state shape change bumped the (then) checkpoint state version to 2.
- **Reply events.** `{"op":"reply","id":"<comment id>","author":"agent",
  "kind":"reply","text":"…"}` appends one turn to a live comment's
  conversation. `author` is `user` or `agent`. `kind` is `reply` (`text` a
  non-empty string) or, for a user only, `approve` or `unapprove` (`text`
  optional). The reducer stores the turn in the record's `replies` field, a
  list of `{ eid, ts, author, kind, text }` in event order, where `eid` and
  `ts` are the reply event's own. `replies` only grows: no event edits or
  removes a turn, and a reply to an unknown or deleted id is ignored. Whether
  a comment is approved is never stored: it is approved exactly when its last
  turn is a user's `approve`. An answer is no longer an `update` setting
  `response`; a record written before reply events may still carry
  `response`, which is read as an agent turn before those in `replies` and
  never written. The `replies` field bumped the (then) checkpoint state
  version to 4.
- **Append** takes the lock, appends to the highest-numbered segment, fsyncs
  and releases. Readers do not lock. They tolerate a partial last line, as
  today.
- **Sealing** happens when the active segment passes `segment_max_bytes`
  (default 4 MiB). This replaces `log_max_bytes`. Under the lock, in order:
  1. Write `N.refs`: `{"sha": <sha256 of segment N>, "refs": [...]}`, the
     hashes referenced by segment N and the hash of the bytes they were
     read from, written with an atomic rename.
  2. Create `N+1.jsonl` with O_EXCL, containing only its header, then fsync
     it and the directory.

  A crash after step 1 leaves an extra refs file, which is harmless. Sealing
  never renames or links an event file.
- **Writers stay out of sealed segments.** Sealing and appending both hold
  the lock, and a writer always appends to the highest-numbered segment. So
  nothing is written to a sealed segment.
- **Sync.** A reader (`store/reader.lua`) holds its position in memory: the
  segment, the offset read to, and what it saw there (the inode, the last
  256 bytes before the offset, the hash of each stretch of bytes read, and
  each sealed segment's stat identity). Sync reads in steps
  (`reader.read`): it reads the next segment first; if
  that exists, it reads the current one whole and moves on, else it reads
  the rest of the current one. Each file is read once per step, through one
  fd, and the inode, tail, events and stat identity are all taken from that
  read. A
  read is checked against the position (same inode, not shorter, same last
  256 bytes) before the position moves; a git checkout that replaced,
  removed or rewrote a segment fails the check, and so does a next segment
  whose header `journal_id` differs from the one in memory. Either way the
  review is loaded again. A rewrite in place is told from an append by the
  last 256 bytes read at each sync, and by every byte read (each stretch's
  hash) at a move-on.

## State

- **Bounded trash.** `trash` and `removed` keep only the newest
  `reduce.TRASH_KEEP` (1000) removals, plus every removal of the newest
  removing event, so undo of the last delete or clear stays whole. The
  reducer prunes the oldest after each delete and clear, so the state is
  bounded by the live comments plus that tail rather than by every deletion
  ever made. `TRASH_KEEP` is a module constant, never a user option: every
  replay must agree for every config. Raw events stay forever; only the
  reduced state is bounded. An id pruned from the trash is no longer known
  to the reducer, so an `add` or `import` of it is applied rather than
  ignored as a duplicate, and `:ReviewTrash` / `:ReviewRestore {id}` cannot
  reach it.
- **Load.** Replay every segment from segment 1 to the end.
- **No checkpoints.** Earlier versions wrote checkpoints (the replayed
  state at a journal position, in `checkpoints/`) to shorten loads. Their
  checks read the whole journal anyway, so they saved a few milliseconds at
  most, and were removed (see As implemented). Nothing deletes old
  `checkpoints/` dirs: they may be deleted by hand.
- **Never delete anything in `events/`.** One exception: `qfr.lua adopt` replaces a target journal that never held a comment (only a header and an empty import, from before fgb6), since it holds no history to lose.

## Locking

**flock through LuaJIT FFI**: `ffi.cdef'int flock(int, int);'` and
`ffi.C.flock(fd, LOCK_EX + LOCK_NB)` on `journal.lock` (landed in 5ajb, store/lock.lua). This works in the
Neovim on this machine (it returned 0 on 2026-09-29) and needs no library
beyond libc.

- **Taking the lock.** Retry the non-blocking call with a short sleep, up to
  the current 1 s budget. Hold it only for appends, sealing
  and GC, never while rendering. x5ft already moved rendering out.
- **Release is automatic.** The kernel releases the lock when the process
  exits or crashes. The mkdir lock taken inside it (below) still relies on
  its pid file, `stale()` and `STALE_SECONDS`.
- **Not reentrant across fds.** flock is per open file description. Keep one
  fd per lock file per process, plus the existing `lock_held` guard, and key
  that guard by lock path. That also fixes the Opus finding that a single
  global flag skips the lock for another review.
- **Fallback.** Without FFI (PUC Lua build) or on Windows, keep today's
  mkdir lock behind the same `with_lock` interface. Windows could use
  `LockFileEx` later.
- **Every mutation takes both locks** (hp7k). Under the flock, `with_lock`
  also takes the mkdir lock (`loc.lock`), in that order, so a Neovim still
  running pre-flock code, or a process whose flock failed and fell back
  (below), is excluded by it. The usual mkdir rules apply to `loc.lock`: one
  naming a dead pid (`log.pid_alive` false) or this process's own pid, or
  with no pid and older than `STALE_SECONDS`, is broken through break_lock;
  one naming a live pid is waited on (up to 1 s, on top of up to 1 s on the
  flock) and never removed. Trade-off: after a crash under the flock,
  recovery now also depends on pid liveness for `loc.lock`; if the dead
  holder's pid is reused by a live process, writes time out until the dir is
  removed. Restarting every Neovim
  after updating is still advised (README), since older versions' own rules
  are not changed by this.
- **flock errors are not contention.** Only EWOULDBLOCK/EAGAIN (11 on Linux,
  35 on macOS/BSD) and EINTR are retried. Any other errno (ENOLCK,
  EOPNOTSUPP on some NFS/FUSE mounts) falls back (iv2p's decision) to the
  mkdir lock alone, with one warning naming the errno, instead of a 1 s
  spin then "Timed out". ENOLCK (37 on Linux, 77 on macOS/BSD) is transient:
  it falls back for that call only, and flock is tried again on the next.
  Any other errno falls back for that review for the rest of the session.
  A holder that fell back and a holder on the flock exclude each other
  through `loc.lock` (above). A nested call on a review whose flock or
  mkdir lock is already held runs under the outer lock, so a nested call
  inside an ENOLCK fallback neither retries flock nor breaks its own lock.

## Indexes

The reducer keeps `state.index.by_id` (id → live comment record; the
trash is already keyed by id) in memory, updated by every reducer function
that changes `comments`. The `by_path` index that z2v4 added for
positions is not a reducer index: it is a view-side index in
store/view.lua (`view.in_file` / `store.in_file`), built lazily from the
live comments and cleared by `set_comments`, and it is never serialised
either. Reducer indexes are never serialised: the index is built as the
events are replayed (`reduce.reindex` rebuilds it, O(n)). Duplicate checks and
lookups are O(1), which removes the O(n²) cost of adding many comments;
update and delete still scan `comments` for the record's position, since
records are replaced rather than changed in place.

## Snapshots

Every event is kept, so every snapshot an event references must be kept
too, or history can't show its code. GC therefore only removes orphans:
snapshots that were written but whose event never landed (a crash between
`snapshots.put` and the append).

- **Live set.** The union of every sealed segment's `.refs` and the hashes
  in the whole active segment. A
  `.refs` whose `sha` is not the segment's current hash (the segment was
  replaced), or in the old bare-list format, is treated as missing. A
  sealed segment with no `.refs` (crash) is rebuilt
  under the lock from a 64-hex scan of its bytes (`segment.refs_of`, the same
  scan as at seal time), and the `.refs` file is written then.
- **Removal rule.** Delete a snapshot only if it is not in the live set and
  older than 24 h. The 24 h grace covers a put whose event is still being
  written.
- **When GC runs.** At most once a day per review, gated by the mtime of a
  `gc.stamp` file, under the lock. It no longer runs at every Neovim start.
- **What is still scanned.** The regex scan over all segments is gone. The
  whole active segment is still scanned.
- **When GC stops.** GC deletes nothing when it finds no segments
  (events/ missing, or its listing failed), or when a file it needs
  can't be read or has a header this version doesn't read.

## Migration

### Later format changes

- **Events are never rewritten.** A change to an event's shape ships as an
  upcaster in the reducer (keyed by the segment header `v`, or a per-event
  field) that maps old events to the new shape when they are read.
- **State-shape changes** need nothing more: the state is only ever built
  by replaying the events.
- **Legacy `comments.json` import** (store/migrate.lua) is unchanged: it
  appends an `import` event to the active segment.
- **Repo-relative filenames (bean fgb6).** A comment record's `filename`
  may be relative to the project root. `add` and `import` events write it
  that way (record.relativize) when the file is under `loc.root` and the
  review is in the default per-project dir (`loc.per_project`: one root per
  dir; never with `storage_file`, a string `storage_dir` or a function
  `storage_dir`, which may map several roots to one dir). Other files stay
  absolute. `update`, `restore`, `delete` and `clear` copy the logged
  record, so they keep whichever form it was written in. The reader
  (record.normalize via view.view_of) joins a relative name to `loc.root`,
  never the cwd, and passes an absolute one through, so old segments read
  exactly as before. **No upcaster:** the
  reducer never interprets `filename` (it keys on `id`),
  so the state shape is unchanged. Resolution on read is the compatibility
  layer, and existing segments are never rewritten. *Downgrade:* an older
  plugin makes a relative name absolute against the cwd (`:p`), so it
  misplaces those comments unless Neovim runs at the project root.
- **Adopting a review (`qfr.lua adopt`, store/adopt.lua).** The dir key
  stays the realpath hash of the root. A moved project adopts its old dir:
  under the lock of the current dir and the lock of the old
  one, every `events/NNNNNN.jsonl` is copied (read and write, fsync'ed,
  never `link`: the active segment is appended to) into
  `events.adopt-<pid>/`, which is renamed to `events/`. Then `snapshots/`
  is copied, while `.refs` are skipped (derived and
  rebuilt). It refuses when the current dir already holds a segment or a
  `comments.json` (no merge semantics), when the old dir
  has no journal, and outside the per-project dir. Records logged with
  absolute names keep naming the old location: they are not remapped.

### Options

- `log_max_bytes` becomes `segment_max_bytes`. The old name is accepted with
  a deprecation note.
- `log_retention_days` is removed, because events are permanent. When it is
  set, warn once and ignore it.
- `checkpoint_every` and `checkpoint_keep` are removed with checkpoints.
  When either is set, warn once and ignore it.

## As implemented (bean un0y)

Corrections to the plan above, and where the code differs from it.

**Corrections**

- **2a. `log.pid_alive` stays.** The mkdir lock (the fallback backend, and
  the one nested inside the flock) still uses it to judge a stale lock.
- **2d. The mkdir lock inside the flock** (`lock.with_lock`). Where the
  mkdir lock is itself the backend, it is taken once.
- **2h. Segments are created with a temp file and `link(2)`**
  (`segment.create`): the header (and, for a new review, its import) is
  written to `events.tmp.<pid>`, fsynced, and linked to its segment name.
  `link` fails with EEXIST when another Neovim created that segment first,
  so a segment is never created twice, never seen without its header, and
  never renamed over.

**Other decisions**

- The journal interface is narrowed: `store/migrate.lua` and
  `store/sync.lua` no longer call `journal.reset/reduced/synced/set_readonly/
  unsaved`; they use `switch`, `load`, `load_readonly`,
  `read_tail`, `create`, `append` and the state views.
- **The legacy import follows the legacy review's journal**: with
  `storage_file` once set to the legacy global file, its review is read from
  `<legacy>.events/` (nothing else is read). When the legacy file changed after that
  review imported it, its records are re-imported only if their ids appear
  in none of the review's raw events (every event is replayed),
  not merely if its pruned state lacks them: a deletion
  pruned from the bounded trash is not resurrected. An id-less record is
  matched by file name, line and body against every comment record those
  events carried (and the live comments), so a deleted one stays deleted too.
- **No save command.** Every change is in the journal as it is made.
- **Code layout.** Segment files (listing, paths, `.refs`, `create`, durable
  writes) are in `store/segment.lua`.
- **The tail read checks the inode** of the active segment: a segment
  replaced by another file (e.g. the journal deleted and started again by
  another Neovim) makes the journal reload from the start.
- **A no-op sync makes 2 stats**: the active segment, and segment N+1 (to
  notice a seal by another Neovim).
- **No checkpoints (quickfix-review-nvim-njq9).** Checkpoints saved a load
  a few milliseconds at most, as their checks still read the whole journal,
  so they were removed: every load replays from segment 1, the save
  command went (every change is already on disk), and `checkpoint_every` and
  `checkpoint_keep` are ignored with a warning. Old `checkpoints/` dirs are
  never read, written or deleted by this version, and may be deleted by
  hand; an older version beside it still writes and prunes them.
- **Tests.** Tests of in-place log rewrites are replaced by "a journal
  replaced by another one is loaded from the start": segments are never
  rewritten in place. `test_sealing.lua` covers sealing.
- **`:ReviewHistory`** reads every segment, and shows the last 50 events, or
  every event of one comment.

## Documented unknowns (settle empirically in the beans)

1. **flock on network filesystems** (NFS, 9p, SSHFS). Linux emulates flock
   with fcntl locks on NFS; others may silently succeed. Out of scope.
   Document that the storage dir must be local.
2. **Load time.** Every load replays the whole journal: 2 to 5 ms on the
   largest reviews measured (quickfix-review-nvim-njq9), so checkpoints
   were removed. Measure again if reviews grow much larger.

## Why not SQLite

WAL-mode SQLite would give the same locking and index behaviour.
But it needs `libsqlite3` through FFI:

- It fails to load on NixOS without setting `vim.g.sqlite_clib_path`
  (checked on this machine 2026-09-29).
- The plugin would no longer be dependency-free.
- The review would become a binary file that can't be grepped or read
  without a library.

This design gets the same properties with plain JSONL and one libc call.
