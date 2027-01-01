package messenger

import (
	"database/sql"
	"net/http"
	"net/http/httptest"
	"testing"

	"go.mau.fi/whatsmeow/proto/waAdv"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types"
)

func TestReviewStaleLogoutCannotWipeCurrentAccount(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:?_foreign_keys=on")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec("CREATE TABLE threads(id TEXT); INSERT INTO threads VALUES ('new')"); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, userID: 222, backfill: newBackfillCoordinator()}
	mux := http.NewServeMux()
	registerLogoutRoute(mux, state, db)
	req := httptest.NewRequest("POST", "/v1/logout?wipe=1", nil)
	req.Header.Set(accountIDHeader, "111")
	rec := httptest.NewRecorder()
	accountScopeHandler(mux, state).ServeHTTP(rec, req)
	var count int
	if err = db.QueryRow("SELECT COUNT(*) FROM threads").Scan(&count); err != nil {
		t.Fatal(err)
	}
	if rec.Code != http.StatusConflict || state.userID != 222 || count != 1 {
		t.Fatalf("status=%d user=%d count=%d", rec.Code, state.userID, count)
	}
}

func TestReviewMissingVersionPreservesDevice(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:?_foreign_keys=on")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	store := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err = store.Upgrade(t.Context()); err != nil {
		t.Fatal(err)
	}
	// Exercise the populated-device branch with the real schema using a
	// transaction-free fixture table replacement only in this isolated database.
	if _, err = db.Exec("DROP TABLE whatsmeow_device; CREATE TABLE whatsmeow_device(jid TEXT PRIMARY KEY); INSERT INTO whatsmeow_device VALUES ('device'); DELETE FROM whatsmeow_version"); err != nil {
		t.Fatal(err)
	}
	if err = repairWhatsmeowSchemaIfVersionMissing(t.Context(), db); err == nil {
		t.Fatal("unknown schema must not be assigned a version")
	}
	var count int
	if err = db.QueryRow("SELECT COUNT(*) FROM whatsmeow_device").Scan(&count); err != nil || count != 1 {
		t.Fatalf("device lost: %d %v", count, err)
	}
}

func TestReviewLateReadPreservesUnread(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:?_foreign_keys=on")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec("CREATE TABLE threads(id TEXT PRIMARY KEY,updated_at INTEGER,unread INTEGER,last_read_at INTEGER); INSERT INTO threads VALUES ('2',1798303409789,1,0); CREATE TABLE sync_events(sequence INTEGER PRIMARY KEY,thread_id TEXT)"); err != nil {
		t.Fatal(err)
	}
	if err = persistLocalReadState(t.Context(), db, nil, "2", 1798303405000); err != nil {
		t.Fatal(err)
	}
	var unread int
	if err = db.QueryRow("SELECT unread FROM threads").Scan(&unread); err != nil || unread != 1 {
		t.Fatalf("unread=%d err=%v", unread, err)
	}
}

func TestReviewRecoverCurrentSchemaWithDevice(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:?_foreign_keys=on")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	store := sqlstore.NewWithDB(db, "sqlite3", nil)
	if err = store.Upgrade(t.Context()); err != nil {
		t.Fatal(err)
	}
	device := store.NewDevice()
	jid := types.NewJID("12345", types.DefaultUserServer)
	device.ID = &jid
	device.Account = &waAdv.ADVSignedDeviceIdentity{Details: []byte{1}, AccountSignature: make([]byte, 64), AccountSignatureKey: make([]byte, 32), DeviceSignature: make([]byte, 64)}
	if err = device.Save(t.Context()); err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec("DELETE FROM whatsmeow_version"); err != nil {
		t.Fatal(err)
	}
	if err = repairWhatsmeowSchemaIfVersionMissing(t.Context(), db); err != nil {
		t.Fatal(err)
	}
	if err = store.Upgrade(t.Context()); err != nil {
		t.Fatal(err)
	}
	if err = repairWhatsmeowSchemaIfVersionMissing(t.Context(), db); err != nil {
		t.Fatal(err)
	}
	restored, err := store.GetDevice(t.Context(), jid)
	if err != nil || restored == nil || restored.NoiseKey == nil || *restored.NoiseKey.Priv != *device.NoiseKey.Priv {
		t.Fatalf("device not preserved: err=%v missing=%v keyMissing=%v", err, restored == nil, restored != nil && restored.NoiseKey == nil)
	}
}

func TestReviewLateSendDoesNotReplaceNewerPreview(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	_, err = db.Exec(`
 CREATE TABLE messages(id TEXT PRIMARY KEY,thread_id TEXT,sender_id TEXT,body TEXT,timestamp INTEGER,outgoing INTEGER,send_status INTEGER,reply_to_id TEXT,reply_to_sender_id TEXT,reply_to_snippet TEXT);
 CREATE TABLE threads(id TEXT PRIMARY KEY,snippet TEXT,updated_at INTEGER,unread INTEGER,last_read_at INTEGER);
 INSERT INTO threads VALUES ('2','newer',1798303409789,1,0);
 CREATE TABLE outbox(request_id TEXT PRIMARY KEY,state TEXT,message_id TEXT);
 INSERT INTO outbox VALUES ('r','sending','');
 CREATE TABLE sync_events(thread_id TEXT);`)
	if err != nil {
		t.Fatal(err)
	}
	send := textSend{request: "r", thread: 2, self: 1, body: "older"}
	if err = send.save(t.Context(), db, sendAck{"sent", "m1", 1798303405000}); err != nil {
		t.Fatal(err)
	}
	var snippet string
	var unread int
	if err = db.QueryRow("SELECT snippet,unread FROM threads WHERE id='2'").Scan(&snippet, &unread); err != nil {
		t.Fatal(err)
	}
	if snippet != "newer" || unread != 1 {
		t.Fatalf("snippet=%q unread=%d", snippet, unread)
	}
}

func TestReviewHistoryResetOnlyClearsCurrentAccount(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec(`CREATE TABLE backend_meta(key TEXT PRIMARY KEY,value TEXT);
 INSERT INTO backend_meta VALUES ('secure_history_device:222','d'),('secure_history_backfill:222:t','c'),('secure_history_device:111','other')`); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, userID: 222}
	mux := http.NewServeMux()
	registerHistoryRoutes(mux, state)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest("POST", "/v1/history/reset", nil))
	var count int
	if err = db.QueryRow("SELECT COUNT(*) FROM backend_meta WHERE key='secure_history_device:111'").Scan(&count); err != nil {
		t.Fatal(err)
	}
	if rec.Code != 200 || count != 1 {
		t.Fatalf("status=%d other=%d", rec.Code, count)
	}
	if err = db.QueryRow("SELECT COUNT(*) FROM backend_meta").Scan(&count); err != nil || count != 1 {
		t.Fatalf("remaining=%d err=%v", count, err)
	}
}

func TestReviewWipePreservesOtherAccountDrafts(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec(`CREATE TABLE backend_meta(key TEXT PRIMARY KEY,value TEXT);
 INSERT INTO backend_meta VALUES ('messenger_user_id','222');
 CREATE TABLE drafts(account_id TEXT,thread_id TEXT,body TEXT);
 INSERT INTO drafts VALUES ('222','t','current'),('111','t','other')`); err != nil {
		t.Fatal(err)
	}
	state := &messengerRuntime{db: db, userID: 222, backfill: newBackfillCoordinator()}
	mux := http.NewServeMux()
	registerLogoutRoute(mux, state, db)
	rec := httptest.NewRecorder()
	req := httptest.NewRequest("POST", "/v1/logout?wipe=1", nil)
	req.Header.Set(accountIDHeader, "222")
	mux.ServeHTTP(rec, req)
	var account string
	if err = db.QueryRow("SELECT account_id FROM drafts").Scan(&account); err != nil {
		t.Fatal(err)
	}
	if rec.Code != 200 || account != "111" {
		t.Fatalf("status=%d account=%s", rec.Code, account)
	}
}
