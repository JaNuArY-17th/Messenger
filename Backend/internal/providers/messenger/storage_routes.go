package messenger

import (
	"database/sql"
	"encoding/json"
	"net/http"
)

const clearableVideoBlobsWhere = `attachment_kind = 'video' AND local_data IS NOT NULL AND (playable_url != '' OR (is_encrypted != 0 AND direct_path != ''))`

func writeStorageJSON(w http.ResponseWriter, payload any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(payload)
}

func registerMediaStorageRoutes(mux *http.ServeMux, db *sql.DB) {
	mux.HandleFunc("GET /v1/media/storage-stats", func(w http.ResponseWriter, r *http.Request) {
		var count int64
		var totalBytes int64
		if err := db.QueryRowContext(r.Context(), `SELECT COUNT(*), COALESCE(SUM(length(local_data)), 0) FROM message_attachments WHERE `+clearableVideoBlobsWhere).Scan(&count, &totalBytes); err != nil {
			http.Error(w, "failed to read storage stats", http.StatusInternalServerError)
			return
		}
		writeStorageJSON(w, map[string]int64{
			"dbVideoBlobCount": count,
			"dbVideoBlobBytes": totalBytes,
		})
	})

	mux.HandleFunc("POST /v1/media/storage-clear", func(w http.ResponseWriter, r *http.Request) {
		var count int64
		var totalBytes int64
		if err := db.QueryRowContext(r.Context(), `SELECT COUNT(*), COALESCE(SUM(length(local_data)), 0) FROM message_attachments WHERE `+clearableVideoBlobsWhere).Scan(&count, &totalBytes); err != nil {
			http.Error(w, "failed to inspect video storage", http.StatusInternalServerError)
			return
		}
		if count == 0 {
			writeStorageJSON(w, map[string]int64{
				"clearedCount": 0,
				"freedBytes":   0,
			})
			return
		}
		res, err := db.ExecContext(r.Context(), `UPDATE message_attachments SET local_data = NULL WHERE `+clearableVideoBlobsWhere)
		if err != nil {
			http.Error(w, "failed to clear video blobs", http.StatusInternalServerError)
			return
		}
		cleared, _ := res.RowsAffected()
		if cleared > 0 {
			_, _ = db.ExecContext(r.Context(), `VACUUM`)
		}
		writeStorageJSON(w, map[string]int64{
			"clearedCount": cleared,
			"freedBytes":   totalBytes,
		})
	})
}
