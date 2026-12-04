//go:build !linux

package main

import "syscall"

// Hors Linux (tests sur le Mac) : mêmes métadonnées, sans attributs étendus.
func statFile(path string) (candidate, bool) {
	var stat syscall.Stat_t
	if syscall.Lstat(path, &stat) != nil {
		return candidate{}, false
	}
	return candidate{path: path, size: stat.Size, mode: uint32(stat.Mode), uid: stat.Uid, gid: stat.Gid,
		inode: stat.Ino, dev: uint64(stat.Dev), mtime: stat.Mtimespec.Sec}, true
}

func hasXattrs(string) bool { return false }
