package database

import (
	"os"

	"golang.org/x/sys/windows"
)

// lockExclusive takes a non-blocking lock that is released when file is closed
// or the process dies. LockFileEx is mandatory for the locked range, so lock a
// byte far beyond the content to keep the PID readable while the lock is held.
func lockExclusive(file *os.File) error {
	return windows.LockFileEx(
		windows.Handle(file.Fd()),
		windows.LOCKFILE_EXCLUSIVE_LOCK|windows.LOCKFILE_FAIL_IMMEDIATELY,
		0, 1, 0,
		&windows.Overlapped{OffsetHigh: 1 << 30},
	)
}
