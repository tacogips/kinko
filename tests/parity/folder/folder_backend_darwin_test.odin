#+test
package parity_folder

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import "../../../src/folder"
import "../../../src/storage"
import "../../fixture/folders"

@(test)
TestHdiutilPathUsesSystemBinary :: proc(t: ^testing.T) {
	when ODIN_OS == .Darwin {
		testing.expect_value(t, folder.HDIUTIL_PATH, "/usr/bin/hdiutil")
	} else {
		skip_case("hdiutil is available on macOS")
	}
}

@(test)
TestFolderBackendEnvDoesNotSetPath :: proc(t: ^testing.T) {
	env := folder.BACKEND_ENV
	testing.expect_value(t, len(env), 1)
	testing.expect_value(t, env[0], "LANG=C")
}

Image_Case :: enum { Image_Symlink, Storage_Symlink, Image_File, Missing, Invalid_ID }

check_image :: proc(t: ^testing.T, which: Image_Case, want: string) {
	when ODIN_OS != .Darwin {
		skip_case("hdiutil is available on macOS")
		return
	}
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) do return
	record := w.record
	if which == .Invalid_ID {
		record.folder_id = "../outside"
	} else {
		if !ok(t, folder.ensure_storage(&w.sys, w.rt.opts.data_dir, &record, A())) do return
		image, ae := storage.join_path(w.storage_dir, "macos.sparsebundle", A())
		if !testing.expect(t, ae == nil) do return
		defer delete(image, A())
		switch which {
		case .Image_Symlink:
			if !symlink(t, w.rt.opts.path, image) do return
		case .Image_File:
			if !ok(t, storage.write_private(nil, image, bytes("not an image"), A())) do return
		case .Storage_Symlink:
			if !ok(t, storage.remove_tree(nil, w.storage_dir, A())) || !symlink(t, w.rt.opts.path, w.storage_dir) do return
		case .Missing, .Invalid_ID:
		}
	}
	be := folder.os_deps().backend
	target := folder.Target{&w.sys, w.rt.opts.data_dir, &record, w.point, A()}
	if which != .Missing {
		expect_error(t, be.ensure(be.ctx, &target, "fixture\n", A()), want)
	}
	expect_error(t, be.mount(be.ctx, &target, "fixture\n", A()), want)
}

@(test)
TestHdiutilFolderBackendRejectsSymlinkedImagePath :: proc(t: ^testing.T) {
	check_image(t, .Image_Symlink, "folder image path must not be a symlink")
}

@(test)
TestHdiutilFolderBackendRejectsSymlinkedStorageDirectory :: proc(t: ^testing.T) {
	check_image(t, .Storage_Symlink, "folder storage path must not be a symlink")
}

@(test)
TestHdiutilFolderBackendRejectsNonDirectoryImagePath :: proc(t: ^testing.T) {
	check_image(t, .Image_File, "folder image path exists and is not a directory")
}

@(test)
TestHdiutilFolderBackendMountRequiresExistingImagePath :: proc(t: ^testing.T) {
	check_image(t, .Missing, "folder image path does not exist")
}

@(test)
TestHdiutilFolderBackendRejectsInvalidFolderStorageID :: proc(t: ^testing.T) {
	check_image(t, .Invalid_ID, "folder storage id must")
}

PLIST_HEAD :: `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>images</key><array><dict><key>system-entities</key><array><dict>`
PLIST_TAIL :: "</dict></array></dict></array></dict></plist>"

expect_mount :: proc(t: ^testing.T, mountpoint, nodes: string, want: bool) {
	xml, ae := strings.concatenate({PLIST_HEAD, nodes, PLIST_TAIL}, A())
	if !testing.expect(t, ae == nil) do return
	defer delete(xml, A())
	state, err := folder.listed_mount(nil, bytes(xml), mountpoint, A())
	if ok(t, err) do testing.expect_value(t, state, want)
}

@(test)
TestParseHdiutilInfoMountedRequiresExactMountpoint :: proc(t: ^testing.T) {
	expect_mount(t, "/workspace/private", "<key>mount-point</key><string>/workspace/private-alt</string>", false)
}

@(test)
TestParseHdiutilInfoPlistMountedAcceptsExactMountpoint :: proc(t: ^testing.T) {
	expect_mount(t, "/fixture-volumes/space folder", "<key>dev-entry</key><string>/dev/disk8</string><key>mount-point</key><string>/fixture-volumes/space folder</string>", true)
}

@(test)
TestParseHdiutilInfoPlistMountedRejectsDifferentMountpoint :: proc(t: ^testing.T) {
	expect_mount(t, "/fixture-volumes/private", "<key>mount-point</key><string>/fixture-volumes/other</string>", false)
}

@(test)
TestParseHdiutilInfoPlistMountedRejectsMalformedPlist :: proc(t: ^testing.T) {
	_, e := folder.listed_mount(nil, bytes("<plist><key>mount-point</key><string>/private</string></bad>"), "/private", A())
	expect_error(t, e, "parse hdiutil plist")
}

@(test)
TestParseHdiutilInfoMountedAcceptsExactMountpoint :: proc(t: ^testing.T) {
	expect_mount(t, "/workspace/private", "<key>mount-point</key><string>/workspace/private</string>", true)
}

@(test)
TestParseHdiutilInfoMountedAcceptsLabeledMountpoint :: proc(t: ^testing.T) {
	expect_mount(t, "/workspace/my private", "<key> mount-point </key><string>/workspace/my private</string>", true)
}

@(test)
TestParseHdiutilInfoMountedAcceptsLabeledMountpointWithColon :: proc(t: ^testing.T) {
	expect_mount(t, "/workspace/private:work", "<key>mount-point</key><string>/workspace/private:work</string>", true)
}

@(test)
TestParseHdiutilInfoPlistMountedResolvesSymlinkedMountpoint :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !symlink(t, w.rt.opts.path, w.point) do return
	b: [4096]byte
	expect_mount(t, w.point, fmt.bprintf(b[:], "<key>mount-point</key><string>%s</string>", w.rt.opts.path), true)
	expect_mount(t, w.rt.opts.path, fmt.bprintf(b[:], "<key>mount-point</key><string>%s</string>", w.point), true)
}

@(test)
TestParseHdiutilInfoPlistMountedFallsBackToCleanPathWhenUnresolvable :: proc(t: ^testing.T) {
	expect_mount(t, "/nonexistent/parent/private", "<key>mount-point</key><string>/nonexistent/other/../parent/private</string>", true)
}

@(test)
TestCanonicalizeMountpointForComparisonResolvesSymlinks :: proc(t: ^testing.T) {
	w: folders.Workspace
	defer folders.teardown(&w)
	if !setup(t, &w) || !symlink(t, w.rt.opts.path, w.point) do return
	testing.expect(t, folder.same_mount(nil, w.point, w.rt.opts.path, A()))
	testing.expect(t, !folder.same_mount(nil, w.root, w.rt.opts.path, A()))
}

@(test)
TestCanonicalizeMountpointForComparisonFallsBackWhenMissing :: proc(t: ^testing.T) {
	testing.expect(t, folder.same_mount(nil, "/missing/../other", "/other", A()))
	testing.expect(t, !folder.same_mount(nil, "/missing", "/other", A()))
}

@(test)
blank_plist_mountpoint_does_not_match_working_directory :: proc(t: ^testing.T) {
	cwd, err := os.get_working_directory(A())
	if !testing.expect(t, err == nil) do return
	defer delete(cwd, A())
	expect_mount(t, cwd, "<key>mount-point</key><string> \t </string>", false)
}
