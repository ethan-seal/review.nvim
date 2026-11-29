# Journal v3: permanent events

This doc carries the argument for the storage redesign. The edits are in the
beans that link here: flock locking, the segmented journal
and the `comments.json` migration, and reducer indexes. Line references are as
of the store split (quickfix-review-nvim-b8r8).

## Goals

1. **Every event is kept forever, byte for byte.** Nothing the plugin does
   deletes or rewrites an event. `:ReviewHistory` can always show the full
   history of every comment.
2. **Sync cost does not grow with history.** A sync reads only the tail
   since the last one; a load replays every event.
3. **Derived data is disposable.** In-memory indexes are rebuilt from the
   events on every load. They are never the source of truth, so they can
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
  000002.jsonl          active segment: the only file appended to
snapshots/                    unchanged, content-addressed
journal.lock                  empty file, locked with flock
                              (<storage_file>.journal.lock when storage_file is set)
```

In a git repo the default storage directory is `<root>/.review/`,
laid out so that what is tracked is only what other clones need:

```
events/                       tracked
  .gitattributes              `*.jsonl merge=union`
  000001.jsonl ...            segments, as above
snapshots/                    tracked
local/                        untracked
  .gitignore                  `*`: local/ ignores itself
  journal.lock, lock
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
merge. A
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
  (default 4 MiB). This replaces `log_max_bytes`. Under the lock, create
  `N+1.jsonl` with O_EXCL, containing only its header, then fsync it and the
  directory. Sealing never renames or links an event file.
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

- **Unbounded trash.** `trash` and `removed` keep every removal ever made,
  so `:ReviewTrash` lists and `:ReviewRestore {id}` restores every deleted
  or cleared comment, and an `add` of any removed id is ignored as a
  duplicate. The reduced state grows with every deletion (about 11 MB for
  10k removals).
- **Load.** Replay every segment from segment 1 to the end.
- **No checkpoints.** Earlier versions wrote checkpoints (the replayed
  state at a journal position, in `checkpoints/`) to shorten loads. Their
  checks read the whole journal anyway, so they saved a few milliseconds at
  most, and were removed (see As implemented). Nothing deletes old
  `checkpoints/` dirs: they may be deleted by hand.
- **Never delete anything in `events/`.** One exception: `qfr.lua adopt` replaces a target journal that holds no comment: nothing live, trashed or removed after replay, and only a header and historical imports in its raw history, no other event, since it holds no review to lose.
- **Historical imports (bean bjt8).** `import` events, written by the one-time import of legacy review files in earlier versions, have no reducer: replay skips them as an unknown op, so their comments never load, nor reach the trash. They stay in `events/` and `:ReviewHistory` shows them. Because a later event on an imported comment (a clear, delete, update, reply, ...) then leaves nothing in the replayed state, adopt's target guard also scans the raw events and refuses any event other than a header or an import.

## Locking

**flock through LuaJIT FFI**: `ffi.cdef'int flock(int, int);'` and
`ffi.C.flock(fd, LOCK_EX + LOCK_NB)` on `journal.lock` (landed in 5ajb, store/lock.lua). This works in the
Neovim on this machine (it returned 0 on 2026-09-29) and needs no library
beyond libc.

- **Taking the lock.** Retry the non-blocking call with a short sleep, up to
  the current 1 s budget. Hold it only for appends and sealing, never while
  rendering. x5ft already moved rendering out.
- **Release is automatic.** The kernel releases the lock when the process
  exits or crashes. The mkdir lock taken inside it (below) still relies on
  its pid file and `stale()`.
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
  recording no pid (see below), is broken through break_lock; one naming a
  live pid is waited on (up to 1 s, on top of up to 1 s on the flock) and
  never removed. Trade-off: after a crash under the flock, recovery now also
  depends on pid liveness for `loc.lock`; if the dead holder's pid is reused
  by a live process, writes time out until the dir is removed.
- **The mkdir lock is published, not made.** `take` makes a private folder
  beside the lock (mode 0700, `<lock>.<8 hex>.tmp.<pid>`), writes `<pid>\n`
  into its `pid` file, and renames it onto the lock path in one step: a
  rename onto an empty folder replaces it, onto one holding a file it fails
  (EEXIST or ENOTEMPTY), so a lock another process holds is never replaced.
  A lock therefore never exists without its whole pid. `take` returns `'ok'`
  only after reading its own pid back. A failed rename is `busy` while a
  folder is at the lock path, else `lost` (Windows cannot rename onto a
  folder, and its error for that is unverified). A Neovim killed before the
  rename leaves only the private folder, which a later startup sweeps once
  its pid is dead and it is an hour old (`maintenance.sweep_tmp`).
- **No age rule.** `read_pid` is the single judge of a pid file: a pid for
  data matching `^(%d+)\n`; `missing` for an open that failed with `ENOENT`;
  `torn` for any other data; `unreadable` for any other failure, one with no
  error name included. `stale` breaks a missing or torn lock at once, whatever
  the folder's mtime or the clock, never an unreadable one (EMFILE or EIO on a
  live holder's pid file times out instead), and a pid by its liveness.
  `break_lock` reads again first: missing is acted on only by `rmdir`, which
  fails on a lock published since (never empty); the same pid, or torn again,
  is renamed aside (`<lock>.<8 hex>.tmp.<pid>`) and removed; anything else is
  left alone. Not covered: a dead lock judged by two breakers, the first
  removing it and a taker publishing between the second's re-read and its
  rename; a pid reused after a reboot.
- **An unreadable pid file of its own lock is retried, then reported.**
  `holds` is the one check that a lock names this store's pid, for `release`
  and for `take`'s read-back. An `unreadable` read there is repeated every
  10 ms until 0.5 s of the store's `hrtime` have passed since the first
  failure (a descriptor shortage that passes); any other result, a missing
  or torn file or another pid (a contested release, a moved lock), is judged
  at once. `stale` and `break_lock` still read once. Still unreadable: the
  lock is left, not removed, as it cannot be shown to be this store's, and a
  folder it removed could be another holder's. `release` raises `review:
  Could not read <lock>/pid (<error>): the review's lock stays held by this
  Neovim. Close this Neovim to free it for the others.` at ERROR, and
  `with_lock` still returns true and fn's results (fn ran, so false would
  read as "not added"); `take` returns nil and the message, so `with_lock`
  returns false and fn does not run, instead of timing out on a lock naming
  a running Neovim. This Neovim's next change clears the lock once reads
  work: `stale` judges a lock naming its own pid stale.
- **A file or link at the lock path is refused, never moved.** After any
  attempt that did not take the lock, `with_mkdir` lstats the lock path. An
  entry that is not a folder (a file, or a symbolic link, even one to a
  folder) returns at once with `The review's lock <path> is a file, not a
  folder. Remove it and try again.` (`a symbolic link` for a link): it is
  not waited on, judged stale or renamed aside, because a blocked path
  cannot be waited out and moving the user's file is not the plugin's to do.
  lstat, never stat: a link to a folder would read as a folder, and
  `break_lock` would then move the link and `unlock` delete its target's pid
  file. Every change to the comments refuses until the entry is removed;
  opening and showing comments work as before. A path gone by the next
  look is retried as usual.
- **Older versions.** An older version makes the lock folder, then writes its
  pid. A newer Neovim finding it in between reads no pid and clears it at once,
  where the old rule waited 10 s. Under the flock the flock excludes them; with
  the mkdir lock alone (no FFI, Windows, a filesystem refusing flock), two
  Neovims can write. Restart every Neovim after updating (README).
- **No fsync before the publish.** A lock only matters to running processes,
  which share the page cache: there the rename is atomic and the pid is whole
  before it. A power cut kills every holder, so any lock on disk afterwards is
  stale. Without an fsync the filesystem may keep the rename but not the pid
  file inside it (ext4 can commit a rename before the new file's data; POSIX
  orders nothing unsynced; `test/sim_fs.lua` models each change as lost until
  fsynced). Every outcome is cleared:

  | What survives the cut | What the next add sees | Result |
  |---|---|---|
  | Nothing | No lock | Takes it |
  | The private folder, not renamed | No lock, a leftover folder | Takes it; a later startup sweeps the folder |
  | The rename, the pid file missing or empty | A lock recording no Neovim | Clears it at once, then takes it |
  | The rename and the whole pid | A lock naming a dead pid | Clears it, then takes it |

  An fsync would only turn the third row into the fourth, at the cost of an
  fsync on every add.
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
too, or history can't show its code. Snapshots are never deleted.

- **Write order.** `snapshots.put` writes the snapshot (temp file, fsync,
  rename, directory fsync) before the event naming it is appended. An event
  never names a missing snapshot: when the put fails, the event carries no
  sha, or the change is not made.
- **Orphans stay.** A crash or failed append between the put and the append
  leaves a snapshot no event names. It is kept: it only follows a failure,
  and costs one file's size (tens of KB). Snapshots are content-addressed, so
  deleting one would need proof that no event, and no other Neovim about to
  append, names it; that proof was a garbage collector with per-segment
  `.refs` sidecars, a daily stamp and a grace period, removed as not worth
  its cost.
- **Leftovers of the GC.** `.refs` files (in `events/`, or `local/refs/` in
  the repo) and `gc.stamp` written by older versions are never read, written
  or deleted by this version, and may be deleted by hand; an older version
  beside it still writes them and collects orphans.

## Migration

### Later format changes

- **Events are never rewritten.** A change to an event's shape ships as an
  upcaster in the reducer (keyed by the segment header `v`, or a per-event
  field) that maps old events to the new shape when they are read.
- **State-shape changes** need nothing more: the state is only ever built
  by replaying the events.
- **Repo-relative filenames (bean fgb6).** A comment record's `filename`
  may be relative to the project root. `add` events (and the historical `import` events) write it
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
  is copied. It refuses when the current dir already holds a segment (no
  merge semantics), when the old dir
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
  (`segment.create`): the header is
  written to `events.tmp.<pid>`, fsynced, and linked to its segment name.
  `link` fails with EEXIST when another Neovim created that segment first,
  so a segment is never created twice, never seen without its header, and
  never renamed over.

**Other decisions**

- The journal interface is narrowed: `store/migrate.lua` and
  `store/sync.lua` no longer call `journal.reset/reduced/synced/set_readonly/
  unsaved`; they use `switch`, `load`,
  `read_tail`, `create`, `append` and the state views.
- **No save command.** Every change is in the journal as it is made.
- **Code layout.** Segment files (listing, paths, `create`) are in
  `store/segment.lua`.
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
- **No snapshot GC.** Orphan snapshots are kept (see Snapshots). The temp
  files crashed writers leave are still swept, once a session
  (`store/maintenance.lua`).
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
