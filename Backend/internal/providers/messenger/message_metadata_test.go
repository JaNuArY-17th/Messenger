package messenger

import (
	"context"
	"database/sql"
	"testing"
)

func TestLoadMessageMetadataBatchesAndGroupsChatMetadata(t *testing.T) {
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	_, err = db.Exec(`CREATE TABLE backend_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); CREATE TABLE contacts (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT ''); CREATE TABLE reactions (message_id TEXT, actor_id TEXT, emoji TEXT, count INTEGER); CREATE TABLE message_attachments (attachment_id TEXT, message_id TEXT, filename TEXT, mime_type TEXT, attachment_kind TEXT NOT NULL DEFAULT '', playable_url TEXT, preview_url TEXT, preview_width INTEGER NOT NULL DEFAULT 0, preview_height INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0, duration_ms INTEGER NOT NULL DEFAULT 0, direct_path TEXT NOT NULL DEFAULT '', is_encrypted INTEGER NOT NULL DEFAULT 0, local_data BLOB, link_description TEXT NOT NULL DEFAULT ''); INSERT INTO contacts VALUES ('u1', 'Alice', 'https://fbcdn.net/a.jpg'); INSERT INTO reactions VALUES ('m1', 'u1', '👍', 1), ('m1', 'u2', '👍', 1), ('m1', 'u3', '❤️', 1); INSERT INTO message_attachments (attachment_id, message_id, filename, mime_type, playable_url, preview_url, preview_width, preview_height) VALUES ('att/1', 'm1', 'photo.png', 'image/png', 'https://fbcdn.net/file', '', 800, 600), ('att2', 'm2', 'doc.pdf', 'application/pdf', '', '', 0, 0)`)
	if err != nil {
		t.Fatal(err)
	}
	metadata, err := loadMessageMetadata(context.Background(), db, []string{"m1", "m2", "m3"})
	if err != nil {
		t.Fatal(err)
	}
	if len(metadata) != 3 {
		t.Fatalf("metadata entries = %d, want one per message", len(metadata))
	}
	if got := metadata["m1"].Reactions; len(got) != 2 || got[0]["count"] != 1 || got[1]["count"] != 2 {
		t.Fatalf("grouped reactions = %v, want sorted emoji counts 1 and 2", got)
	}
	if got := metadata["m1"].Attachments; len(got) != 1 || got[0]["id"] != "att/1" || got[0]["kind"] != "image" || got[0]["url"] != "messengernative-media://media/att%2F1" {
		t.Fatalf("image metadata = %v", got)
	}
	if got := metadata["m2"].Attachments; len(got) != 1 || got[0]["kind"] != "file" || got[0]["url"] != "" {
		t.Fatalf("file metadata = %v", got)
	}
	if len(metadata["m3"].Reactions) != 0 || len(metadata["m3"].Attachments) != 0 {
		t.Fatalf("empty message metadata must be non-nil arrays: %+v", metadata["m3"])
	}
}
