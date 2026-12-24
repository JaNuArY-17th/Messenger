package zalo

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"testing"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

func TestExportHistorySeparatesAccountsAndOmitsSession(t *testing.T) {
	s := openTestZaloState(t)
	_, err := s.db.Exec("INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing,recalled) VALUES('a','u-1','m1','1','A','visible',1,0,0),('b','u-2','m2','2','B','private',2,0,0)")
	if err != nil {
		t.Fatal(err)
	}
	var output bytes.Buffer
	if err := exportHistory(context.Background(), s.db, "a", &output); err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(output.Bytes(), []byte("visible")) || bytes.Contains(output.Bytes(), []byte("private")) {
		t.Fatalf("unexpected export %s", output.String())
	}
}

func TestOutboxIncludesTimestampAndIsAccountScoped(t *testing.T) {
	s := openTestZaloState(t)
	_, err := s.db.Exec("INSERT INTO zalo_sends(account,request_id,thread,body,state,created_at) VALUES('a','r','u-1','test','uncertain',123),('b','s','u-2','other','uncertain',456)")
	if err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest("GET", "/v1/zalo/outbox", nil)
	req = req.WithContext(context.WithValue(req.Context(), httpapi.AccountIDKey{}, "a"))
	rec := httptest.NewRecorder()
	s.outbox(rec, req)
	var rows []struct {
		ClientRequestID string `json:"clientRequestID"`
		CreatedAt       int64  `json:"createdAt"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &rows); err != nil {
		t.Fatal(err)
	}
	if rec.Code != 200 || len(rows) != 1 || rows[0].ClientRequestID != "r" || rows[0].CreatedAt != 123 {
		t.Fatalf("unexpected outbox response: %d %s", rec.Code, rec.Body.String())
	}
}

func TestPrivacySettingsFilterUnknownAndMissingValues(t *testing.T) {
	settings, err := publicPrivacySettings(json.RawMessage(`{"show_online_status":true,"view_birthday":2,"receive_message":9,"setting_2FA_status":1,"add_friend_via_phone":null,"secret":"private"}`))
	if err != nil {
		t.Fatal(err)
	}
	if len(settings) != 3 || settings["show_online_status"] != 1 || settings["view_birthday"] != 2 || settings["setting_2FA_status"] != 1 {
		t.Fatalf("unexpected settings: %v", settings)
	}
	if validPrivacySetting("setting_2FA_status", 1) {
		t.Fatal("2FA must use dedicated endpoint")
	}
}

func TestInboxIncludesLocalPreferences(t *testing.T) {
	s := openTestZaloState(t)
	_, err := s.db.Exec("INSERT INTO zalo_threads(account,id,title,updated) VALUES('a','u-1','Test',1); INSERT INTO zalo_thread_prefs(account,id,category,priority,hidden_local) VALUES('a','u-1','Work',1,1)")
	if err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest("GET", "/v1/zalo/inbox", nil)
	req = req.WithContext(context.WithValue(req.Context(), httpapi.AccountIDKey{}, "a"))
	rec := httptest.NewRecorder()
	s.inbox(rec, req)
	var rows []thread
	if err := json.Unmarshal(rec.Body.Bytes(), &rows); err != nil {
		t.Fatal(err)
	}
	if rec.Code != 200 || len(rows) != 1 || !rows[0].HiddenLocal || rows[0].Category != "Work" || rows[0].Priority != 1 {
		t.Fatalf("unexpected inbox %d %s", rec.Code, rec.Body.String())
	}
}

func TestLocalMessageFlagsPreserveIndependentValues(t *testing.T) {
	s := openTestZaloState(t)
	update := func(account, body string) map[string]bool {
		req := httptest.NewRequest("POST", "/", bytes.NewBufferString(body))
		req.SetPathValue("id", "u-1")
		req = req.WithContext(context.WithValue(req.Context(), httpapi.AccountIDKey{}, account))
		rec := httptest.NewRecorder()
		s.toggleMessageFlag(rec, req)
		if rec.Code != 200 {
			t.Fatalf("update failed: %d %s", rec.Code, rec.Body.String())
		}
		var response struct {
			Starred     bool `json:"starred"`
			LocalPinned bool `json:"localPinned"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &response); err != nil {
			t.Fatal(err)
		}
		return map[string]bool{"starred": response.Starred, "pinned": response.LocalPinned}
	}
	update("a", `{"messageID":"m","starred":true}`)
	if f := update("a", `{"messageID":"m","localPinned":true}`); !f["starred"] || !f["pinned"] {
		t.Fatalf("lost flag: %v", f)
	}
	if f := update("b", `{"messageID":"m","localPinned":true}`); f["starred"] || !f["pinned"] {
		t.Fatalf("account leak: %v", f)
	}
	if f := update("a", `{"messageID":"m","localPinned":false}`); !f["starred"] || f["pinned"] {
		t.Fatalf("incorrect clear: %v", f)
	}
}
