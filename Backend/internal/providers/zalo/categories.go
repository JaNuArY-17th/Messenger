package zalo

import (
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"net/http"
	"regexp"
	"sort"
	"strings"

	"messenger-native/backend/internal/infrastructure/httpapi"
)

type zaloCategory struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Color    string `json:"color"`
	Position int    `json:"position"`
}

var categoryColorPattern = regexp.MustCompile(`^#[0-9A-Fa-f]{6}$`)

var defaultZaloCategories = []zaloCategory{
	{Name: "Khách hàng", Color: "#EF4444", Position: 0},
	{Name: "Gia đình", Color: "#E91EBA", Position: 1},
	{Name: "Công việc", Color: "#F97316", Position: 2},
	{Name: "Bạn bè", Color: "#F5B900", Position: 3},
	{Name: "Trả lời sau", Color: "#42C77A", Position: 4},
	{Name: "Đồng nghiệp", Color: "#1677FF", Position: 5},
}

func legacyCategoryID(name string) string {
	sum := sha256.Sum256([]byte(strings.ToLower(strings.TrimSpace(name))))
	return "legacy-" + hex.EncodeToString(sum[:8])
}

// bootstrapCategories is idempotent and account-scoped. It seeds the initial
// tag palette once and migrates the previous single-string category once.
func (s *state) bootstrapCategories(account string) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.Exec(`INSERT OR IGNORE INTO zalo_category_bootstrap(account) VALUES(?)`, account); err != nil {
		return err
	}
	var seeded, migrated int
	if err = tx.QueryRow(`SELECT defaults_seeded,legacy_migrated FROM zalo_category_bootstrap WHERE account=?`, account).Scan(&seeded, &migrated); err != nil {
		return err
	}
	if seeded == 0 {
		for _, item := range defaultZaloCategories {
			if _, err = tx.Exec(`INSERT OR IGNORE INTO zalo_categories(account,id,name,color,position) VALUES(?,?,?,?,?)`, account, randomID(), item.Name, item.Color, item.Position); err != nil {
				return err
			}
		}
		if _, err = tx.Exec(`UPDATE zalo_category_bootstrap SET defaults_seeded=1 WHERE account=?`, account); err != nil {
			return err
		}
	}
	if migrated == 0 {
		rows, qerr := tx.Query(`SELECT id,category FROM zalo_thread_prefs WHERE account=? AND trim(category)<>''`, account)
		if qerr != nil {
			return qerr
		}
		type legacy struct{ thread, name string }
		var old []legacy
		for rows.Next() {
			var item legacy
			if err = rows.Scan(&item.thread, &item.name); err != nil {
				rows.Close()
				return err
			}
			item.name = strings.TrimSpace(item.name)
			old = append(old, item)
		}
		if err = rows.Err(); err != nil {
			rows.Close()
			return err
		}
		rows.Close()
		for _, item := range old {
			id := legacyCategoryID(item.name)
			if _, err = tx.Exec(`INSERT OR IGNORE INTO zalo_categories(account,id,name,color,position) VALUES(?,?,?,?,?)`, account, id, item.name, "#7B8494", 1000); err != nil {
				return err
			}
			var actualID string
			if err = tx.QueryRow(`SELECT id FROM zalo_categories WHERE account=? AND name=?`, account, item.name).Scan(&actualID); err != nil {
				return err
			}
			if _, err = tx.Exec(`INSERT OR IGNORE INTO zalo_thread_categories(account,thread,category_id) VALUES(?,?,?)`, account, item.thread, actualID); err != nil {
				return err
			}
		}
		if _, err = tx.Exec(`UPDATE zalo_category_bootstrap SET legacy_migrated=1 WHERE account=?`, account); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func (s *state) categories(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	if err := s.bootstrapCategories(account); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	rows, err := s.db.QueryContext(r.Context(), `SELECT id,name,color,position FROM zalo_categories WHERE account=? ORDER BY position,name,id`, account)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	result := []zaloCategory{}
	for rows.Next() {
		var item zaloCategory
		if err := rows.Scan(&item.ID, &item.Name, &item.Color, &item.Position); err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		result = append(result, item)
	}
	if rows.Err() != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, result)
}

func (s *state) saveCategory(w http.ResponseWriter, r *http.Request) {
	account := httpapi.AccountID(r.Context())
	var in zaloCategory
	if !decode(w, r, &in) {
		return
	}
	if r.Method == http.MethodPut {
		pathID := strings.TrimSpace(r.PathValue("id"))
		if pathID == "" {
			http.Error(w, "Invalid category", 400)
			return
		}
		if in.ID != "" && in.ID != pathID {
			http.Error(w, "Category ID mismatch", 400)
			return
		}
		in.ID = pathID
	}
	in.Name = strings.TrimSpace(in.Name)
	in.Color = strings.ToUpper(strings.TrimSpace(in.Color))
	if len([]rune(in.Name)) == 0 || len([]rune(in.Name)) > 40 || !categoryColorPattern.MatchString(in.Color) || in.Position < 0 || in.Position > 10000 {
		http.Error(w, "Invalid category", 400)
		return
	}
	if err := s.bootstrapCategories(account); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	if in.ID == "" {
		in.ID = randomID()
		_, err := s.db.ExecContext(r.Context(), `INSERT INTO zalo_categories(account,id,name,color,position) VALUES(?,?,?,?,?)`, account, in.ID, in.Name, in.Color, in.Position)
		if err != nil {
			http.Error(w, "Category name already exists or database unavailable", 409)
			return
		}
	} else {
		if len(in.ID) > 64 {
			http.Error(w, "Invalid category", 400)
			return
		}
		result, err := s.db.ExecContext(r.Context(), `UPDATE zalo_categories SET name=?,color=?,position=? WHERE account=? AND id=?`, in.Name, in.Color, in.Position, account, in.ID)
		if err != nil {
			http.Error(w, "Category name already exists or database unavailable", 409)
			return
		}
		changed, _ := result.RowsAffected()
		if changed == 0 {
			http.Error(w, "Category not found", 404)
			return
		}
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, in)
}

func (s *state) deleteCategory(w http.ResponseWriter, r *http.Request) {
	account, id := httpapi.AccountID(r.Context()), r.PathValue("id")
	if id == "" || len(id) > 64 {
		http.Error(w, "Invalid category", 400)
		return
	}
	tx, err := s.db.BeginTx(r.Context(), nil)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer tx.Rollback()
	result, err := tx.ExecContext(r.Context(), `DELETE FROM zalo_categories WHERE account=? AND id=?`, account, id)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	changed, _ := result.RowsAffected()
	if changed == 0 {
		http.Error(w, "Category not found", 404)
		return
	}
	if _, err = tx.ExecContext(r.Context(), `DELETE FROM zalo_thread_categories WHERE account=? AND category_id=?`, account, id); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	if err = tx.Commit(); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	s.revision.Add(1)
	httpapi.WriteJSON(w, map[string]string{"state": "deleted"})
}

func (s *state) threadCategories(w http.ResponseWriter, r *http.Request) {
	key := r.PathValue("id")
	if _, _, ok := parseThread(key); !ok {
		http.Error(w, "Invalid thread", 400)
		return
	}
	account := httpapi.AccountID(r.Context())
	if err := s.bootstrapCategories(account); err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	if r.Method == http.MethodPut {
		var in struct {
			CategoryIDs []string `json:"categoryIDs"`
		}
		if !decode(w, r, &in) || len(in.CategoryIDs) > 100 {
			if len(in.CategoryIDs) > 100 {
				http.Error(w, "Too many categories", 400)
			}
			return
		}
		unique := make(map[string]struct{}, len(in.CategoryIDs))
		for _, id := range in.CategoryIDs {
			if id == "" || len(id) > 64 {
				http.Error(w, "Invalid category", 400)
				return
			}
			unique[id] = struct{}{}
		}
		ids := make([]string, 0, len(unique))
		for id := range unique {
			ids = append(ids, id)
		}
		sort.Strings(ids)
		tx, err := s.db.BeginTx(r.Context(), nil)
		if err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		defer tx.Rollback()
		for _, id := range ids {
			var exists int
			if err = tx.QueryRowContext(r.Context(), `SELECT 1 FROM zalo_categories WHERE account=? AND id=?`, account, id).Scan(&exists); err != nil {
				http.Error(w, "Category not found", 404)
				return
			}
		}
		if _, err = tx.ExecContext(r.Context(), `DELETE FROM zalo_thread_categories WHERE account=? AND thread=?`, account, key); err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		for _, id := range ids {
			if _, err = tx.ExecContext(r.Context(), `INSERT INTO zalo_thread_categories(account,thread,category_id) VALUES(?,?,?)`, account, key, id); err != nil {
				http.Error(w, "Database unavailable", 500)
				return
			}
		}
		if err = tx.Commit(); err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		s.revision.Add(1)
	}
	rows, err := s.db.QueryContext(r.Context(), `SELECT c.id,c.name,c.color,c.position FROM zalo_categories c JOIN zalo_thread_categories tc ON tc.account=c.account AND tc.category_id=c.id WHERE tc.account=? AND tc.thread=? ORDER BY c.position,c.name`, account, key)
	if err != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	defer rows.Close()
	result := []zaloCategory{}
	for rows.Next() {
		var item zaloCategory
		if err := rows.Scan(&item.ID, &item.Name, &item.Color, &item.Position); err != nil {
			http.Error(w, "Database unavailable", 500)
			return
		}
		result = append(result, item)
	}
	if rows.Err() != nil {
		http.Error(w, "Database unavailable", 500)
		return
	}
	httpapi.WriteJSON(w, result)
}

func hydrateThreadCategories(db *sql.DB, account string, threads []thread) error {
	if len(threads) == 0 {
		return nil
	}
	rows, err := db.Query(`SELECT tc.thread,c.id,c.name,c.color,c.position FROM zalo_thread_categories tc JOIN zalo_categories c ON c.account=tc.account AND c.id=tc.category_id WHERE tc.account=? ORDER BY c.position,c.name`, account)
	if err != nil {
		return err
	}
	defer rows.Close()
	index := make(map[string]int, len(threads))
	for i := range threads {
		index[threads[i].ID] = i
	}
	for rows.Next() {
		var threadID string
		var item zaloCategory
		if err := rows.Scan(&threadID, &item.ID, &item.Name, &item.Color, &item.Position); err != nil {
			return err
		}
		if i, ok := index[threadID]; ok {
			threads[i].Categories = append(threads[i].Categories, item)
		}
	}
	return rows.Err()
}

func hydrateStrangerFlags(db *sql.DB, account string, threads []thread) error {
	var complete bool
	if err := db.QueryRow(`SELECT completed FROM zalo_friend_sync WHERE account=?`, account).Scan(&complete); err != nil && err != sql.ErrNoRows {
		return err
	}
	if !complete {
		return nil
	}
	rows, err := db.Query(`SELECT user_id FROM zalo_friend_ids WHERE account=?`, account)
	if err != nil {
		return err
	}
	defer rows.Close()
	friends := make(map[string]bool)
	for rows.Next() {
		var uid string
		if scanErr := rows.Scan(&uid); scanErr != nil {
			return scanErr
		}
		friends[uid] = true
	}
	if err := rows.Err(); err != nil {
		return err
	}
	for i := range threads {
		if threads[i].IsGroup {
			continue
		}
		uid := strings.TrimPrefix(threads[i].ID, "u-")
		isStranger := !friends[uid]
		threads[i].IsStranger = &isStranger
	}
	return nil
}
