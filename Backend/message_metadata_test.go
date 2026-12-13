package main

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
	_, err = db.Exec(`CREATE TABLE reactions (message_id TEXT, actor_id TEXT, emoji TEXT, count INTEGER); CREATE TABLE message_attachments (attachment_id TEXT, message_id TEXT, filename TEXT, mime_type TEXT, playable_url TEXT, preview_url TEXT); INSERT INTO reactions VALUES ('m1', 'u1', '👍', 1), ('m1', 'u2', '👍', 1), ('m1', 'u3', '❤️', 1); INSERT INTO message_attachments VALUES ('att/1', 'm1', 'photo.png', 'image/png', 'https://fbcdn.net/file', ''), ('att2', 'm2', 'doc.pdf', 'application/pdf', '', '')`)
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
