package main

import (
	"database/sql"
	"encoding/hex"
	"net/http"
	"os"
	"path/filepath"
)

// The server owns these files even for audio indexed from a read-only source.
func (s *catalog) attachmentPath(id, kind string) string {
	suffix := ".cover"
	if kind == "video" {
		suffix = ".video.mkv"
	}
	return filepath.Join(s.cfg.Library, id+suffix)
}

func (s *catalog) hasAttachment(id, kind string, size int64) bool {
	info, err := os.Lstat(s.attachmentPath(id, kind))
	return err == nil && info.Mode().IsRegular() && info.Size() == size
}

func (s *catalog) uploadAttachment(w http.ResponseWriter, r *http.Request, kind string) {
	id, hash := r.PathValue("id"), r.URL.Query().Get("sha256")
	if _, err := hex.DecodeString(hash); len(hash) != 64 || err != nil {
		http.Error(w, "invalid checksum", 400)
		return
	}
	var one int
	if err := s.db.QueryRow("SELECT 1 FROM files WHERE id=?", id).Scan(&one); err != nil {
		http.NotFound(w, r)
		return
	}
	limit := int64(1 << 30)
	if kind == "cover" {
		limit = 8 << 20
	}
	s.receiveFile(w, r, hash, limit, func(tmp string, size int64) {
		var old string
		var oldSize int64
		err := s.db.QueryRow("SELECT hash,size FROM attachments WHERE track_id=? AND kind=?", id, kind).Scan(&old, &oldSize)
		if err != nil && err != sql.ErrNoRows {
			fail(w, err)
			return
		}
		if err == nil && s.hasAttachment(id, kind, oldSize) {
			if old != hash {
				http.Error(w, "attachment already exists", http.StatusConflict)
			} else {
				w.WriteHeader(http.StatusNoContent)
			}
			return
		}
		path := s.attachmentPath(id, kind)
		if err = os.Link(tmp, path); err != nil {
			fail(w, err)
			return
		}
		if _, err = s.db.Exec("INSERT OR REPLACE INTO attachments(track_id,kind,hash,size) VALUES(?,?,?,?)", id, kind, hash, size); err != nil {
			os.Remove(path)
			fail(w, err)
			return
		}
		w.WriteHeader(http.StatusCreated)
	})
}
