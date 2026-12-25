//go:build unix

package database

import (
	"os"
	"syscall"
)

// lockExclusive takes a non-blocking lock that is released when file is closed
// or the process dies.
func lockExclusive(file *os.File) error {
	return syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
}
