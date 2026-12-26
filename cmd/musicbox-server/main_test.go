package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestArchive(t *testing.T) {
	dir := t.TempDir()
	s, e := open(config{Data: dir, Library: filepath.Join(dir, "music")})
	if e != nil {
		t.Fatal(e)
	}
	defer s.db.Close()
	h := s.handler("test")
	call := func(method, url, body string, status int) string {
		t.Helper()
		r := httptest.NewRequest(method, url, strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer test")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != status {
			t.Fatalf("%s %d %s", url, w.Code, w.Body.String())
		}
		return w.Body.String()
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest("GET", "/tracks", nil))
	if w.Code != 401 {
		t.Fatal(w.Code)
	}
	data := "test audio bytes"
	path := fmt.Sprintf("/tracks/%x", sha256.Sum256([]byte(data)))
	call("PUT", path+"?name=../bad.mp3", data, 400)
	call("PUT", path+"?name=test.mp3", "wrong", 422)
	call("PUT", path+"?name=test.mp3", data, 201)
	call("PUT", path+"?name=duplicate.mp3", data, 204)
	for _, kind := range []string{"cover", "video"} {
		route := path + "/" + kind
		hash := fmt.Sprintf("%x", sha256.Sum256([]byte(kind)))
		upload := route + "?sha256=" + hash
		call("GET", route, "", 404)
		call("PUT", "/tracks/"+strings.Repeat("0", 64)+"/"+kind+"?sha256="+hash, kind, 404)
		call("PUT", upload, "corrupted", 422)
		call("GET", route, "", 404)
		call("PUT", upload, kind, 201)
		call("PUT", upload, kind, 204)
		call("PUT", route+"?sha256="+strings.TrimPrefix(path, "/tracks/"), data, 409)
		if got := call("GET", route, "", 200); got != kind {
			t.Fatal(got)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", route, nil))
		if w.Code != 401 {
			t.Fatal(w.Code)
		}
	}
	call("PUT", path+"/artists", `["Рома"," Ира ", "ИРА"]`, 204)
	call("PUT", path+"/tags", `["Рок"," Ночной   город ","рок"]`, 204)
	call("PUT", path+"/tags", `null`, 400)
	if err := os.WriteFile(filepath.Join(s.cfg.Library, "copy.mp3"), []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
	s.scan()
	var tracks []track
	if json.Unmarshal([]byte(call("GET", "/tracks", "", 200)), &tracks) != nil || len(tracks) != 1 {
		t.Fatal(tracks)
	}
	if call("GET", path, "", 200) != data {
		t.Fatal("download mismatch")
	}
	if tracks[0].VideoSize != 5 || tracks[0].CoverSize != 5 || tracks[0].CoverHash == tracks[0].VideoHash {
		t.Fatal(tracks)
	}
	if !tracks[0].Edited || strings.Join(tracks[0].Artists, ";") != "Рома;Ира" {
		t.Fatal(tracks)
	}
	if !tracks[0].TagsEdited || strings.Join(tracks[0].Tags, ";") != "Рок;Ночной город" {
		t.Fatal(tracks)
	}
	call("PUT", path+"/artists", `[]`, 204)
	if json.Unmarshal([]byte(call("GET", "/tracks", "", 200)), &tracks) != nil || len(tracks[0].Artists) != 0 {
		t.Fatal(tracks)
	}
	if len(tracks[0].Tags) != 2 {
		t.Fatal("artist changes cleared tags")
	}
	id := tracks[0].ID
	add := fmt.Sprintf(`{"add":{"Mix":[%q]}}`, id)
	call("PUT", "/playlists", add, 200)
	call("PUT", "/playlists", add, 200)
	call("PUT", "/playlists", `{"remove":{"Mix":["bad"]}}`, 400)
	var lists memberships
	if json.Unmarshal([]byte(call("PUT", "/playlists", `{}`, 200)), &lists) != nil || len(lists["Mix"]) != 1 {
		t.Fatal(lists)
	}
	call("PUT", "/playlists", fmt.Sprintf(`{"remove":{"Mix":[%q]}}`, id), 200)
	if call("GET", path, "", 200) != data {
		t.Fatal("playlist removal deleted file")
	}
}

func TestDeviceAccess(t *testing.T) {
	dir := t.TempDir()
	s, err := open(config{Data: dir, Library: dir})
	if err != nil {
		t.Fatal(err)
	}
	defer s.db.Close()
	a, err := s.pair("phone")
	if err != nil {
		t.Fatal(err)
	}
	b, err := s.pair("pc")
	if err != nil {
		t.Fatal(err)
	}
	allowed := func(key string) bool { return s.authorized("Bearer "+key, "") }
	if !allowed(a) || !allowed(b) || allowed("") || allowed("other") {
		t.Fatal("device access")
	}
	if err := s.manage("", "phone"); err != nil {
		t.Fatal(err)
	}
	if allowed(a) || !allowed(b) {
		t.Fatal("revocation")
	}
}

func TestDiscoveryOrigin(t *testing.T) {
	for _, raw := range []string{"", "http://music.example.org", "https://user:pass@music.example.org", "https://music.example.org/token", "https://music.example.org#key"} {
		if _, err := archiveURL(raw); err == nil {
			t.Fatal("accepted unsafe origin", raw)
		}
	}
	if got, err := archiveURL("https://music.example.org:48200/"); err != nil || got != "https://music.example.org:48200" {
		t.Fatal(got, err)
	}
}

func TestTagMigrationRetainsCredits(t *testing.T) {
	dir := t.TempDir()
	cfg := config{Data: dir, Library: filepath.Join(dir, "music")}
	db, err := open(cfg)
	if err != nil {
		t.Fatal(err)
	}
	data := []byte("unchanged file")
	id := fmt.Sprintf("%x", sha256.Sum256(data))
	path := filepath.Join(cfg.Library, id+".mp3")
	if err = os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err = db.index(path, id, "Original.mp3"); err != nil {
		t.Fatal(err)
	}
	if _, err = db.db.Exec(`UPDATE credits SET edited=1;
 INSERT INTO artists VALUES('custom','Custom');
 INSERT INTO track_artists SELECT track_id, 'custom',0 FROM credits;
 DROP TABLE track_tags; DROP TABLE tags; DROP TABLE tag_sets; PRAGMA user_version=2`); err != nil {
		t.Fatal(err)
	}
	if err = db.db.Close(); err != nil {
		t.Fatal(err)
	}
	db, err = open(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer db.db.Close()
	db.scan()
	var artist, name string
	if err = db.db.QueryRow(`SELECT a.name, f.name FROM files f JOIN track_artists ta ON ta.track_id=f.id
 JOIN artists a USING(artist_key) JOIN tag_sets ts ON ts.track_id=f.id WHERE f.id=?`, id).Scan(&artist, &name); err != nil {
		t.Fatal(err)
	}
	if name != "Original.mp3" || artist != "Custom" {
		t.Fatal(name, artist)
	}
}
