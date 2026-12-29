package zalo

import (
	"database/sql"
	"testing"
)

func TestHistoryCursor(t *testing.T) {
	s := testState(t)
	_, err := s.db.Exec(`INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing) VALUES
 ('a','t','2','u','n','',1,0),('a','t','3','u','n','',1,0),
 ('other','t','1','u','n','',1,0),('a','other','1','u','n','',1,0)`)
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		ts   int64
		id   string
		want bool
	}{{0, "", true}, {1, "", false}, {1, "2", false}, {1, "3", true}, {2, "", true}} {
		got, err := s.hasHistoryBefore(t.Context(), "a", "t", c.ts, c.id)
		if err != nil || got != c.want {
			t.Fatalf("%v got %t, %v", c, got, err)
		}
	}
}

func BenchmarkHistoryCursor(b *testing.B) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		b.Fatal(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(1)
	if err = initSchema(db); err != nil {
		b.Fatal(err)
	}
	_, err = db.Exec(`WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<100000)
 INSERT INTO zalo_messages(account,thread,id,sender,name,body,ts,outgoing)
 SELECT 'a','t',printf('%06d',i),'s','n','body',1+(i-1)/2,0 FROM n;`)
	if err != nil {
		b.Fatal(err)
	}
	s := &state{db: db}
	for _, mode := range []string{"old", "new"} {
		b.Run(mode, func(b *testing.B) {
			for b.Loop() {
				var got bool
				var e error
				if mode == "old" {
					e = db.QueryRowContext(b.Context(), `SELECT EXISTS(SELECT 1 FROM zalo_messages WHERE account=? AND thread=? AND (?=0 OR ts<? OR (ts=? AND id<?)))`, "a", "t", 1, 1, 1, "000001").Scan(&got)
				} else {
					got, e = s.hasHistoryBefore(b.Context(), "a", "t", 1, "000001")
				}
				if e != nil || got {
					b.Fatal(got, e)
				}
			}
		})
	}
}
