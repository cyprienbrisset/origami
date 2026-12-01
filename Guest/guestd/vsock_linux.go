//go:build linux

package main

// Écoute vsock native (sans dépendance externe) : socket AF_VSOCK, connexions acceptées
// seulement depuis le CID attendu (l'hôte).

import (
	"fmt"
	"os"
	"syscall"
	"time"
	"unsafe"
)

const afVsock = 40

// Équivalent de struct sockaddr_vm (linux/vm_sockets.h).
type sockaddrVM struct {
	family    uint16
	reserved1 uint16
	port      uint32
	cid       uint32
	flags     uint8
	zero      [3]uint8
}

// Nombre maximal de connexions traitées en même temps.
const maxConnections = 16

func listenVsock(port uint32, allowedCID uint32, idle time.Duration) error {
	fd, err := syscall.Socket(afVsock, syscall.SOCK_STREAM|syscall.SOCK_CLOEXEC, 0)
	if err != nil {
		return fmt.Errorf("socket vsock : %w", err)
	}
	address := sockaddrVM{family: afVsock, port: port, cid: 0xFFFFFFFF} // VMADDR_CID_ANY
	if _, _, errno := syscall.Syscall(syscall.SYS_BIND, uintptr(fd), uintptr(unsafe.Pointer(&address)), unsafe.Sizeof(address)); errno != 0 {
		return fmt.Errorf("bind vsock %d : %w", port, errno)
	}
	if err := syscall.Listen(fd, maxConnections); err != nil {
		return fmt.Errorf("listen vsock : %w", err)
	}
	slots := make(chan struct{}, maxConnections)
	for {
		var peer sockaddrVM
		length := uint32(unsafe.Sizeof(peer))
		connection, _, errno := syscall.Syscall6(syscall.SYS_ACCEPT4, uintptr(fd), uintptr(unsafe.Pointer(&peer)),
			uintptr(unsafe.Pointer(&length)), syscall.SOCK_CLOEXEC, 0, 0)
		if errno == syscall.EINTR || errno == syscall.ECONNABORTED {
			continue
		}
		if errno != 0 {
			return fmt.Errorf("accept vsock : %w", errno)
		}
		cfd := int(connection)
		if peer.cid != allowedCID {
			// Défense en profondeur : seul l'hôte parle à l'agent.
			fmt.Fprintf(os.Stderr, "origami-guestd : connexion refusée depuis le CID %d\n", peer.cid)
			syscall.Close(cfd)
			continue
		}
		timeout := syscall.NsecToTimeval(idle.Nanoseconds())
		_ = syscall.SetsockoptTimeval(cfd, syscall.SOL_SOCKET, syscall.SO_RCVTIMEO, &timeout)
		_ = syscall.SetsockoptTimeval(cfd, syscall.SOL_SOCKET, syscall.SO_SNDTIMEO, &timeout)
		slots <- struct{}{}
		go func() {
			defer func() { <-slots }()
			file := os.NewFile(uintptr(cfd), "vsock")
			defer file.Close()
			serve(file)
		}()
	}
}
