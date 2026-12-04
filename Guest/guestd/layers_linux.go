package main

import "syscall"

// statFile : métadonnées d'un fichier pour la déduplication des couches (sans suivre les liens).
func statFile(path string) (candidate, bool) {
	var stat syscall.Stat_t
	if syscall.Lstat(path, &stat) != nil {
		return candidate{}, false
	}
	return candidate{path: path, size: stat.Size, mode: stat.Mode, uid: stat.Uid, gid: stat.Gid,
		inode: stat.Ino, dev: uint64(stat.Dev), mtime: stat.Mtim.Sec}, true
}

// hasXattrs : le fichier porte des attributs étendus (capacités, marques d'overlayfs), ou ne se lit pas.
func hasXattrs(path string) bool {
	size, err := syscall.Listxattr(path, nil)
	return err != nil || size > 0
}
