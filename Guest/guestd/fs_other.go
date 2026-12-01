//go:build !linux

package main

// Hors Linux, aucun système de fichiers n'est reconnu comme btrfs (les tests simulent).
func isBtrfs(path string) bool { return false }
