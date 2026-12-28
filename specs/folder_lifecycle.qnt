// One registered folder, two owners, other kinko processes and crashes.
// Attachment takes mutation then lifecycle. The purge interval begins after its final guard.
module folder_lifecycle {
  type End = Released | Not_Mounted | Busy_Timeout | Unmount_Failed | Crashed | Never
  // Switches rewritten by the mutant check.
  pure val RETRY_AT_EXIT = true
  pure val CHECK_BEFORE_REMOVE = true
  pure val SAVE_BEFORE_DELETE = true
  pure val KEEP_WHEN_REPLACED = true
  pure val CLEAN_AT_EXIT = true
  pure val CLEAN_FAILED_MOUNT = true
  pure val LOCK_BEFORE_ATTACH = true
  pure val MATCH_DIRECTORY_IDENTITY = true

  val OWNERS = Set(1, 2)
  var registered: bool
  var storage: bool
  var mounted: int            // 0, or the owner that mounted it
  var holding: Set[int]       // owners in the foreground wait
  var ended: int -> End       // how the last ownership of each owner ended
  var busy: bool              // another live process holds the lifecycle lock
  var purging: bool           // purge holds the mutation lock after checking mounts
  var foreign_dir: bool       // history of a replacement made by a non-kinko writer
  var directory: bool         // mount directory exists
  var made: int -> bool       // the owner remembers that it created the mount directory
  // History, not program state: the owner whose latest unlock created the directory
  // that exists now, or 0. Removal, replacement or reuse by the same owner resets it.
  var dir_owner: int
  var code: int               // exit code of the last command
  var last: { op: str, owner: int, flag: str }

  action keep_all = all { registered' = registered, storage' = storage, mounted' = mounted, holding' = holding,
    ended' = ended, busy' = busy, directory' = directory, made' = made, dir_owner' = dir_owner,
    purging' = purging, foreign_dir' = foreign_dir }
  action refuse(c, op, p, f) = all { keep_all, code' = c, last' = { op: op, owner: p, flag: f } }

  action init = all { registered' = false, storage' = false, mounted' = 0, holding' = Set(), ended' = OWNERS.mapBy(_ => Never),
    busy' = false, directory' = false, dir_owner' = 0, purging' = false, foreign_dir' = false,
    made' = OWNERS.mapBy(_ => false), code' = 0, last' = { op: "init", owner: 0, flag: "" } }

  // flag: ok, save_fails, unsynced (config replaced, directory sync failed), crash_before_save, crash_after_save
  action add(f) = if (purging) refuse(12, "add", 0, f) else if (registered) refuse(11, "add", 0, f) else all {
    registered' = f.in(Set("ok", "unsynced", "crash_after_save")),
    storage' = (storage or not(f == "save_fails" or (f == "unsynced" and not(KEEP_WHEN_REPLACED)))),
    mounted' = mounted, holding' = holding, ended' = ended, busy' = busy, directory' = directory, made' = made, dir_owner' = dir_owner,
    purging' = purging, foreign_dir' = foreign_dir,
    code' = if (f.in(Set("save_fails", "unsynced"))) 13 else 0, last' = { op: "add", owner: 0, flag: f } }

  // flag: ok, mount_fails, crash_after_mount
  action unlock(p, f) = all { not(p.in(holding)),
    if (purging and LOCK_BEFORE_ATTACH) refuse(12, "unlock", p, f)
    else if (not(registered)) refuse(11, "unlock", p, f)
    else if (busy) refuse(12, "unlock", p, f)
    else if (not(storage)) refuse(13, "unlock", p, f)
    else if (mounted != 0) refuse(11, "unlock", p, f)
    else val creates = not(directory)
      val left_over = f == "mount_fails" and not(CLEAN_FAILED_MOUNT)
      all {
      mounted' = if (f == "mount_fails") 0 else p,
      holding' = if (f == "ok") holding.union(Set(p)) else holding,
      ended' = if (f == "crash_after_mount") ended.set(p, Crashed) else if (f == "mount_fails") ended.set(p, Not_Mounted) else ended.set(p, Never),
      directory' = (directory or f != "mount_fails" or left_over),
      made' = made.set(p, f != "mount_fails" and creates),
      dir_owner' = if (creates and (f != "mount_fails" or left_over)) p else if (dir_owner == p) 0 else dir_owner,
      registered' = registered, storage' = storage, busy' = busy,
      purging' = purging, foreign_dir' = foreign_dir,
      code' = if (f == "mount_fails") 13 else 0, last' = { op: "unlock", owner: p, flag: f } } }

  // flag: ok, lock_freed (the other process finishes while the owner waits), unmount_fails, crash
  action leave(p, f) = all { p.in(holding),
    val blocked = busy and not(f == "lock_freed" and RETRY_AT_EXIT)
    all {
      registered' = registered, storage' = storage, holding' = holding.exclude(Set(p)),
      busy' = (busy and f != "lock_freed"),
      purging' = purging, foreign_dir' = foreign_dir,
      last' = { op: "leave", owner: p, flag: f },
      if (f == "crash") all { mounted' = mounted, directory' = directory, made' = made, dir_owner' = dir_owner, ended' = ended.set(p, Crashed), code' = 0 }
      else if (blocked) all { mounted' = mounted, directory' = directory, made' = made, dir_owner' = dir_owner, ended' = ended.set(p, Busy_Timeout), code' = 12 }
      else if (mounted != 0 and f == "unmount_fails") all { mounted' = mounted, directory' = directory, made' = made, dir_owner' = dir_owner, ended' = ended.set(p, Unmount_Failed), code' = 13 }
      else {
        val gone = made.get(p) and CLEAN_AT_EXIT and (not(MATCH_DIRECTORY_IDENTITY) or dir_owner == p)
        all { mounted' = 0, directory' = (directory and not(gone)), dir_owner' = if (gone) 0 else dir_owner,
          made' = made.set(p, false), ended' = ended.set(p, Released), code' = 0 } } } }

  action lock_folder(f) =
    if (not(registered)) refuse(11, "lock", 0, f) else if (busy) refuse(12, "lock", 0, f)
    else if (mounted != 0 and f == "unmount_fails") refuse(13, "lock", 0, f)
    else all { mounted' = 0, registered' = registered, storage' = storage, holding' = holding, ended' = ended, busy' = busy,
      purging' = purging, foreign_dir' = foreign_dir,
      directory' = directory, made' = made, dir_owner' = dir_owner, code' = 0, last' = { op: "lock", owner: 0, flag: f } }

  // flag: ok, keep, save_fails, unsynced, crash_between (after the first of the two effects)
  action remove(f) =
    if (not(registered)) refuse(11, "remove", 0, f) else if (purging or busy) refuse(12, "remove", 0, f)
    else if (CHECK_BEFORE_REMOVE and mounted != 0) refuse(11, "remove", 0, f)
    else if (f == "save_fails") refuse(13, "remove", 0, f)
    else all {
      registered' = (f == "crash_between" and not(SAVE_BEFORE_DELETE)),
      storage' = (storage and (f.in(Set("keep", "unsynced")) or (f == "crash_between" and SAVE_BEFORE_DELETE))),
      mounted' = mounted, holding' = holding, ended' = ended, busy' = busy, directory' = directory, made' = made, dir_owner' = dir_owner,
      purging' = purging, foreign_dir' = foreign_dir,
      code' = if (f == "unsynced") 13 else 0, last' = { op: "remove", owner: 0, flag: f } }

  action other(on) = all { busy != on, busy' = on, registered' = registered, storage' = storage, mounted' = mounted, holding' = holding,
    ended' = ended, directory' = directory, made' = made, dir_owner' = dir_owner, purging' = purging, foreign_dir' = foreign_dir,
    code' = 0, last' = { op: "other", owner: 0, flag: if (on) "take" else "free" } }

  action purge_lock(on) = all { purging != on, not(on) or mounted == 0, purging' = on,
    registered' = registered, storage' = storage, mounted' = mounted, holding' = holding, ended' = ended, busy' = busy,
    directory' = directory, made' = made, dir_owner' = dir_owner, foreign_dir' = foreign_dir,
    code' = 0, last' = { op: "purge_lock", owner: 0, flag: if (on) "take" else "free" } }

  action replace_dir = all { directory, mounted == 0, dir_owner.in(holding),
    registered' = registered, storage' = storage, mounted' = mounted, holding' = holding, ended' = ended, busy' = busy,
    directory' = directory, made' = made, dir_owner' = 0, purging' = purging, foreign_dir' = true,
    code' = 0, last' = { op: "replace_dir", owner: 0, flag: "" } }

  // The user or the system detaches the volume.
  action detach = all { mounted != 0, mounted' = 0, registered' = registered, storage' = storage, holding' = holding, ended' = ended,
    busy' = busy, directory' = directory, made' = made, dir_owner' = dir_owner, purging' = purging, foreign_dir' = foreign_dir,
    code' = 0, last' = { op: "detach", owner: 0, flag: "" } }

  action step = any {
    { nondet f = Set("ok", "save_fails", "unsynced", "crash_before_save", "crash_after_save").oneOf() add(f) },
    { nondet p = OWNERS.oneOf() nondet f = Set("ok", "mount_fails", "crash_after_mount").oneOf() unlock(p, f) },
    { nondet p = OWNERS.oneOf() nondet f = Set("ok", "lock_freed", "unmount_fails", "crash").oneOf()
      all { f != "lock_freed" or busy, leave(p, f) } },
    { nondet f = Set("ok", "unmount_fails").oneOf() lock_folder(f) },
    { nondet f = Set("ok", "keep", "save_fails", "unsynced", "crash_between").oneOf() remove(f) },
    { nondet on = Set(true, false).oneOf() other(on) },
    { nondet on = Set(true, false).oneOf() purge_lock(on) },
    replace_dir,
    detach,
  }

  // Encrypted data of a registered folder is never deleted.
  val record_has_storage = registered implies storage
  // Storage is never deleted under a live mount.
  val no_live_delete = mounted != 0 implies storage
  // An owner that ended by itself leaves its mount only for a reported reason:
  // detaching failed, or another process held the lock until the deadline.
  val no_silent_leak = OWNERS.forall(p => (mounted == p and not(p.in(holding))) implies ended.get(p).in(Set(Busy_Timeout, Unmount_Failed, Crashed)))
  // If the lock becomes free during the wait, the folder is closed.
  val freed_closes = (last.op == "leave" and last.flag == "lock_freed") implies mounted == 0
  // A mount directory that an owner created goes away with a clean end and after a failed mount.
  val directory_removed = OWNERS.forall(p => (dir_owner == p and ended.get(p).in(Set(Released, Not_Mounted))) implies not(directory))
  val no_mount_during_purge = purging implies mounted == 0
  val replacement_preserved = foreign_dir implies directory
  val safe = and { record_has_storage, no_live_delete, no_silent_leak, freed_closes, directory_removed, no_mount_during_purge, replacement_preserved }

  // Witnesses, each must be violated.
  val never_second_owner = holding.size() < 2
  val never_foreign_close = not(last.op == "leave" and last.owner == 1 and ended.get(1) == Released and 2.in(holding) and mounted == 0)
  val never_orphan_storage = registered or not(storage)
  val never_kept_directory = not(directory and ended.get(1) == Released and holding == Set() and mounted == 0)
  val never_leak = not(mounted != 0 and holding == Set())
}

module folder_lifecycle_regression {
  import folder_lifecycle.*

  run retryCloseTest = init.then(add("ok")).then(unlock(1, "ok"))
    .then(other(true)).then(leave(1, "lock_freed"))
    .expect(safe and registered and storage and mounted == 0 and not(directory) and code == 0)
    .then(purge_lock(true)).then(unlock(2, "ok"))
    .expect(safe and purging and code == 12)
    .then(purge_lock(false)).then(unlock(2, "ok")).then(detach).then(replace_dir).then(leave(2, "ok"))
    .expect(safe and foreign_dir and directory and code == 0)

  run saveOrderingTest = init.then(add("unsynced")).then(remove("save_fails"))
    .expect(safe and registered and storage and code == 13)

  run failedMountCleansTest = init.then(add("ok")).then(unlock(1, "mount_fails"))
    .expect(safe and mounted == 0 and not(directory) and code == 13)

  run purgeBlocksMountTest = init.then(add("ok")).then(purge_lock(true)).then(unlock(1, "ok"))
    .expect(safe and purging and mounted == 0 and code == 12)

  run replacementSurvivesTest = init.then(add("ok")).then(unlock(1, "ok")).then(detach)
    .then(replace_dir).then(leave(1, "ok"))
    .expect(safe and foreign_dir and directory and code == 0)
}
