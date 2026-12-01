//go:build !linux

package main

import (
	"errors"
	"time"
)

// Hors Linux (tests sur le Mac), pas de vsock : seul le mode --stdio est disponible.
func listenVsock(port uint32, allowedCID uint32, idle time.Duration) error {
	return errors.New("vsock disponible seulement sous Linux")
}
