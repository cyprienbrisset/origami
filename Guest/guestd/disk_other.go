//go:build !linux

package main

import "errors"

var errLinuxOnly = errors.New("disques de la VM : Linux seulement")

func filesystemSpace(string) (uint64, uint64, error) { return 0, 0, errLinuxOnly }
func trimFilesystem(string) (uint64, error)          { return 0, errLinuxOnly }
func isMountPoint(string) bool                       { return false }
