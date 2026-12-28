package sync_kernel

// Pure decisions of the sync planner. No imports, no strings, no pointers.

Shared :: enum u8 { Include, Exclude, Only }
Side   :: enum u8 { Local, Remote } // the side that an operation writes by default
Kind   :: enum u8 { Create, Update, Delete, Adopt, Unchanged, Conflict, Ignore } // numbers are on disk
Reason :: enum u8 {
	None, Remote_Deleted, No_Baseline, Remote_Changed, Remote_Changed_After_Local_Delete,
	Local_Deleted, Local_Changed, Local_Changed_After_Remote_Delete,
}
Resolution  :: enum u8 { None, Local, Remote, Delete_Local, Delete_Remote, Skip }
Refusal     :: enum u8 { None, Local_Absent, Remote_Absent, No_Proof, No_Proof_Local_Wins, No_Side }
Delete_Mode :: enum u8 { Auto, Keep, Confirm }
Effect      :: enum u8 { None, Write_Local, Write_Remote, Delete_Local, Delete_Remote }
Baseline    :: enum u8 { Keep, Record, Drop, Drop_Owned }

// Match holds the results of the string comparisons for one identity.
Match :: struct {
	shared, reserved: bool,
	profiles, profile_in, paths, path_in, keys, key_in: bool, // is there an include list, does it match
	profile_out, path_out, key_out: bool,                     // an exclude rule matches
}

selected :: proc(mode: Shared, m: Match) -> bool {
	if m.reserved || m.key_out || (m.keys && !m.key_in) {
		return false
	}
	if m.shared {
		return mode != .Exclude
	}
	if mode == .Only || m.profile_out || m.path_out {
		return false
	}
	return (!m.profiles || m.profile_in) && (!m.paths || m.path_in)
}

// Seen is one entry on both sides and in the stored baseline.
Seen :: struct {
	has_local, has_remote, has_base: bool,
	same_value:    bool, // local and remote hash are equal
	local_as_base: bool, // local hash equals the baseline hash
	same_revision: bool, // remote revision equals the baseline revision
}

Verdict :: struct { kind: Kind, reason: Reason }

classify :: proc(target: Side, s: Seen) -> Verdict {
	if target == .Local {
		return classify_pull(s)
	}
	return classify_push(s)
}

classify_push :: proc(s: Seen) -> Verdict {
	v := Verdict{.Ignore, .None}
	if s.has_local && !s.has_remote {
		if s.has_base { v = Verdict{.Conflict, .Remote_Deleted} } else { v.kind = .Create }
	} else if s.has_local && s.same_value {
		if s.has_base && s.local_as_base && s.same_revision { v.kind = .Unchanged } else { v.kind = .Adopt }
	} else if s.has_local {
		if !s.has_base {
			v = Verdict{.Conflict, .No_Baseline}
		} else if s.same_revision {
			v.kind = .Update
		} else {
			v = Verdict{.Conflict, .Remote_Changed}
		}
	} else if s.has_remote && s.has_base {
		if s.same_revision { v.kind = .Delete } else { v = Verdict{.Conflict, .Remote_Changed_After_Local_Delete} }
	} else if s.has_base {
		v.kind = .Unchanged
	}
	return v
}

classify_pull :: proc(s: Seen) -> Verdict {
	v := Verdict{.Ignore, .None}
	if s.has_remote && !s.has_local {
		if s.has_base { v = Verdict{.Conflict, .Local_Deleted} } else { v.kind = .Create }
	} else if s.has_remote && s.same_value {
		if s.has_base && s.local_as_base { v.kind = .Unchanged } else { v.kind = .Adopt }
	} else if s.has_remote {
		if !s.has_base {
			v = Verdict{.Conflict, .No_Baseline}
		} else if s.local_as_base {
			v.kind = .Update
		} else {
			v = Verdict{.Conflict, .Local_Changed}
		}
	} else if s.has_local && s.has_base {
		if s.local_as_base { v.kind = .Delete } else { v = Verdict{.Conflict, .Local_Changed_After_Remote_Delete} }
	} else if s.has_base {
		v.kind = .Unchanged
	}
	return v
}

Resolved :: struct { kind: Kind, resolution: Resolution, refusal: Refusal }

// resolve turns a conflict into an action. proof: the remote record may be deleted.
resolve :: proc(want: Resolution, has_local, has_remote, proof: bool) -> Resolved {
	r := Resolved{.Conflict, want, .None}
	if want == .Skip {
		r.kind = .Ignore
	} else if want == .Delete_Local {
		if has_local { r.kind = .Delete } else { r.refusal = .Local_Absent }
	} else if want == .Delete_Remote {
		if !has_remote { r.refusal = .Remote_Absent } else if !proof { r.refusal = .No_Proof } else { r.kind = .Delete }
	} else if want == .Local {
		if has_local && has_remote {
			r.kind = .Update
		} else if has_local {
			r.kind = .Create
		} else if proof {
			r.kind = .Delete
			r.resolution = .Delete_Remote
		} else {
			r.refusal = .No_Proof_Local_Wins
		}
	} else if want == .Remote {
		if has_local && has_remote {
			r.kind = .Update
		} else if has_remote {
			r.kind = .Create
		} else if has_local {
			r.kind = .Delete
			r.resolution = .Delete_Local
		} else {
			r.refusal = .No_Side
		}
	}
	return r
}

// effect names the one side that an action changes. The executor must follow it.
effect :: proc(target: Side, kind: Kind, by: Resolution) -> Effect {
	if kind == .Delete {
		if by == .Delete_Local || (by != .Delete_Remote && target == .Local) { return .Delete_Local }
		return .Delete_Remote
	}
	if kind == .Create || kind == .Update {
		if by == .Remote || (by != .Local && target == .Local) { return .Write_Local }
		return .Write_Remote
	}
	return .None
}

Deletion :: struct { kind: Kind, refused: bool }

// limit_deletion applies the deletion mode to one action.
limit_deletion :: proc(mode: Delete_Mode, kind: Kind, e: Effect, proof: bool) -> Deletion {
	d := Deletion{kind, false}
	if kind != .Delete { return d }
	if mode == .Keep {
		d.kind = .Ignore
	} else {
		d.refused = e == .Delete_Remote && !proof
	}
	return d
}

// baseline_after says what the finished action does to the stored baseline.
baseline_after :: proc(kind: Kind, e: Effect, remote: bool) -> Baseline {
	if kind == .Delete {
		if e == .Delete_Local && remote { return .Drop }
		return .Drop_Owned
	}
	if kind == .Unchanged && !remote { return .Drop }
	if kind == .Ignore || kind == .Conflict { return .Keep }
	return .Record
}
