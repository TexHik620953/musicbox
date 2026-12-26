package main

import (
	"encoding/hex"
	"encoding/json"
	"net/http"
	"strings"
)

type memberships map[string][]string

func (lists memberships) valid() bool {
	for name, ids := range lists {
		if strings.TrimSpace(name) == "" || len(name) > 1024 {
			return false
		}
		for _, id := range ids {
			if len(id) != 64 || id != strings.ToLower(id) {
				return false
			}
			if _, err := hex.DecodeString(id); err != nil {
				return false
			}
		}
	}
	return true
}

// Apply only membership changes since the client's last successful sync.
// Removing an item never deletes the associated audio file.
func (s *catalog) syncPlaylists(w http.ResponseWriter, r *http.Request) {
	var delta struct{ Add, Remove memberships }
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<20)).Decode(&delta); err != nil || !delta.Add.valid() || !delta.Remove.valid() {
		http.Error(w, "invalid playlist changes", 400)
		return
	}
	tx, err := s.db.BeginTx(r.Context(), nil)
	if err != nil {
		fail(w, err)
		return
	}
	defer tx.Rollback()
	apply := func(query string, lists memberships) error {
		if len(lists) == 0 {
			return nil
		}
		stmt, e := tx.Prepare(query)
		if e != nil {
			return e
		}
		defer stmt.Close()
		for name, ids := range lists {
			for _, id := range ids {
				if _, e = stmt.Exec(name, id); e != nil {
					return e
				}
			}
		}
		return nil
	}
	if err = apply("DELETE FROM playlist_tracks WHERE playlist=? AND track_id=?", delta.Remove); err == nil {
		err = apply("INSERT OR IGNORE INTO playlist_tracks VALUES(?,?)", delta.Add)
	}
	if err != nil {
		fail(w, err)
		return
	}
	rows, err := tx.Query("SELECT playlist,track_id FROM playlist_tracks ORDER BY playlist,rowid")
	if err != nil {
		fail(w, err)
		return
	}
	defer rows.Close()
	result := memberships{}
	for rows.Next() {
		var name, id string
		if err = rows.Scan(&name, &id); err != nil {
			fail(w, err)
			return
		}
		result[name] = append(result[name], id)
	}
	if err = rows.Err(); err == nil {
		err = tx.Commit()
	}
	if err != nil {
		fail(w, err)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(result)
}
