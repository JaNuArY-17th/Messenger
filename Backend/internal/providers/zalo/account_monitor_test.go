package zalo

import (
	"testing"

	"github.com/amrakk/zcago/model"
)

func TestMonitorMarksOnlyNewIncomingHistoryUnread(t *testing.T) {
	s := testState(t)
	save := func(id, ts string) {
		t.Helper()
		body := "hello"
		msg := model.TMessage{MsgID: id, UIDFrom: "9", IDTo: "42", TS: ts, Content: model.Content{String: &body}}
		if _, err := s.saveMessage("42", model.NewUserMessage("42", msg), false, true); err != nil {
			t.Fatal(err)
		}
	}
	unread := func() bool {
		t.Helper()
		var value bool
		if err := s.db.QueryRow("SELECT unread FROM zalo_threads WHERE account='42' AND id='u-9'").Scan(&value); err != nil {
			t.Fatal(err)
		}
		return value
	}
	save("1", "1700000000000")
	if unread() {
		t.Fatal("normal historical import marked unread")
	}
	s.monitorOnly = true
	save("2", "1699999999000")
	if unread() {
		t.Fatal("older history marked unread")
	}
	save("3", "1700000001000")
	if !unread() {
		t.Fatal("new incoming history was not marked unread")
	}
}
