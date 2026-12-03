//go:build linux

package main

import (
	"os"
	"path/filepath"
	"syscall"
	"unsafe"
)

func filesystemSpace(path string) (size, free uint64, err error) {
	var stat syscall.Statfs_t
	if err := syscall.Statfs(path, &stat); err != nil {
		return 0, 0, err
	}
	return stat.Blocks * uint64(stat.Bsize), stat.Bavail * uint64(stat.Bsize), nil
}

// FITRIM (linux/fs.h) : _IOWR('X', 121, struct fstrim_range).
const fitrim = 0xC0185879

// trimFilesystem signale au disque virtuel les blocs libres du système de fichiers (fstrim) ;
// renvoie le nombre d'octets signalés.
func trimFilesystem(path string) (uint64, error) {
	file, err := os.Open(path)
	if err != nil {
		return 0, err
	}
	defer file.Close()
	span := struct{ start, length, minimum uint64 }{0, ^uint64(0), 0}
	if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, file.Fd(), fitrim, uintptr(unsafe.Pointer(&span))); errno != 0 {
		return 0, errno
	}
	return span.length, nil
}

// isMountPoint : le dossier n'est pas sur le même périphérique que son parent.
func isMountPoint(path string) bool {
	var self, parent syscall.Stat_t
	if syscall.Stat(path, &self) != nil || syscall.Stat(filepath.Dir(path), &parent) != nil {
		return false
	}
	return self.Dev != parent.Dev
}
