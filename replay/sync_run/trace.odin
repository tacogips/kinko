package main

import "core:encoding/json"
import "../../src/sync/kernel"
import "../../src/sync/run/durable"

resume_mode :: proc(value: json.Value) -> (durable.Resume, bool) {
	switch tag(value) {
	case "Resume_Auto": return .Auto, true
	case "Resume_Require": return .Require, true
	case "Resume_Never": return .Never, true
	}
	return {}, false
}

valid_actions :: proc(value: json.Value) -> (int, bool) {
	rows, ok := value.(json.Array)
	if !ok || len(rows) > 3 do return 0, false
	seen: [3]bool
	for row in rows {
		o, object := row.(json.Object)
		if !object do return 0, false
		e, here, there := number(o["e"]), number(o["here"]), number(o["there"])
		if e < 0 || e >= len(seen) || seen[e] || here < 0 || here > 3 || there < 0 || there > 3 do return 0, false
		seen[e] = true
		_, base := o["base"].(bool)
		_, proof := o["proof"].(bool)
		kind_ok, rule_ok := false, false
		for kind in kernel.Kind do kind_ok |= tag(o["kind"]) == kind_tag(kind)
		for rule in kernel.Resolution do rule_ok |= tag(o["by"]) == rule_tag(rule)
		if !base || !proof || !kind_ok || !rule_ok do return 0, false
	}
	return len(rows), true
}

// Validate the model fields consumed by the adapter before running any code under test.
valid_state :: proc(v: ^State_View, initial, active: bool) -> bool {
	for here, i in v.here {
		if here < 0 || here > 3 || v.there[i] < 0 || v.there[i] > 3 ||
		   v.base[i] < 0 || v.base[i] > 3 || v.owned[i] < 0 || v.owned[i] > 3 || v.copies[i] < 0 {
			return false
		}
	}
	on, has_on := v.mem["on"].(bool)
	_, mem_actions := valid_actions(v.mem["acts"])
	n, checkpoint_actions := valid_actions(v.check["acts"])
	done := number(v.check["done"])
	if !has_on || !mem_actions || !checkpoint_actions || done < 0 || done > n do return false
	phase := tag(v.check["phase"])
	switch phase {
	case "Stored_None": if n != 0 do return false
	case "Stored_Prepared", "Stored_Executing", "Stored_Complete":
	case: return false
	}
	op := v.last["op"].(string) or_else ""
	if initial do return op == "init" && !on && phase == "Stored_None"
	switch op {
	case "start":
		_, valid := resume_mode(v.last["mode"])
		return !active && valid
	case "reset": return !active
	case "edit_here", "edit_there":
		e, val := number(v.last["e"]), number(v.last["v"])
		return (!active || op == "edit_there") && e >= 0 && e < len(v.here) && val >= 0 && val <= 3
	case "tick", "crash":
		task := tag(v.last["task"])
		valid := false
		for step in durable.Do do valid |= task == step_tag(step)
		reply, has_reply := v.last["reply"].(string)
		if !active || !valid || !has_reply do return false
		if task != step_tag(.Send) || op == "crash" do return reply == ""
		return reply == "ok" || reply == "refused" || reply == "lost" || reply == "dropped"
	}
	return false
}
