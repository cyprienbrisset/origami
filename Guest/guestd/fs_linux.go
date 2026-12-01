//go:build linux

package main

import "syscall"

// BTRFS_SUPER_MAGIC (linux/magic.h).
const btrfsMagic = 0x9123683E

func isBtrfs(path string) bool {
	var stat syscall.Statfs_t
	if err := syscall.Statfs(path, &stat); err != nil {
		return false
	}
	return uint32(stat.Type) == btrfsMagic
}
