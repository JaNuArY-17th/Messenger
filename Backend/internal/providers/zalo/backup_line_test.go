package zalo

import (
	"bufio"
	"io"
	"strings"
	"testing"
)

func TestReadBackupLineSkipsOversizedAndContinues(t *testing.T) {
	input := strings.Repeat("x", 16*1024*1024+1) + "\n" + "next\nlast"
	r := bufio.NewReaderSize(strings.NewReader(input), 4096)
	line, oversized, err := readBackupLine(r)
	if len(line) != 0 || !oversized || err != nil {
		t.Fatalf("oversized row: %d %v %v", len(line), oversized, err)
	}
	line, oversized, err = readBackupLine(r)
	if string(line) != "next\n" || oversized || err != nil {
		t.Fatalf("next row: %q %v %v", line, oversized, err)
	}
	line, oversized, err = readBackupLine(r)
	if string(line) != "last" || oversized || err != io.EOF {
		t.Fatalf("final row: %q %v %v", line, oversized, err)
	}
}
