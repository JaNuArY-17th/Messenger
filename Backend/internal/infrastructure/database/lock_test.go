package database

import (
	"bufio"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// TestLockHelperProcess is the child of TestDatabaseLockAcrossProcesses.
func TestLockHelperProcess(t *testing.T) {
	path := os.Getenv("LOCK_HELPER_DATABASE")
	if path == "" {
		t.Skip("helper process only")
	}
	lock, err := AcquireLock(path)
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	os.Stdout.WriteString("locked\n")
	time.Sleep(time.Minute)
}

func TestDatabaseLockAcrossProcesses(t *testing.T) {
	path := filepath.Join(t.TempDir(), "messenger.sqlite")
	child := exec.Command(os.Args[0], "-test.run=^TestLockHelperProcess$")
	child.Env = append(os.Environ(), "LOCK_HELPER_DATABASE="+path)
	stdout, err := child.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := child.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = child.Process.Kill(); _ = child.Wait() })
	if line, err := bufio.NewReader(stdout).ReadString('\n'); err != nil || strings.TrimSpace(line) != "locked" {
		t.Fatalf("helper did not take the lock: %q, %v", line, err)
	}

	started := time.Now()
	if lock, err := AcquireLock(path); err == nil {
		lock.Close()
		t.Fatal("acquired a lock held by another process")
	}
	if time.Since(started) > 5*time.Second {
		t.Fatal("lock contention blocked instead of failing immediately")
	}
	pid, err := os.ReadFile(path + ".lock")
	if err != nil || strings.TrimSpace(string(pid)) != strconv.Itoa(child.Process.Pid) {
		t.Fatalf("lock file content = %q, %v; want the holder's PID", pid, err)
	}

	// A killed process never closes its lock; the OS must release it.
	_ = child.Process.Kill()
	_ = child.Wait()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(20 * time.Millisecond) {
		lock, err := AcquireLock(path)
		if err == nil {
			lock.Close()
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("lock was not released after the holder died: %v", err)
		}
	}
}
