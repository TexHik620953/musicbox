package main

import (
	"database/sql"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/bogem/id3v2/v2"
	"github.com/jfreymuth/oggvorbis"
	"github.com/mewkiz/flac"
	"github.com/mewkiz/flac/meta"
)

const artistSchema = `
CREATE TABLE IF NOT EXISTS artists(artist_key TEXT PRIMARY KEY, name TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS credits(track_id TEXT PRIMARY KEY, edited INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS track_artists(
 track_id TEXT NOT NULL REFERENCES credits(track_id) ON DELETE CASCADE,
 artist_key TEXT NOT NULL REFERENCES artists(artist_key),
 position INTEGER NOT NULL,
 PRIMARY KEY(track_id, artist_key), UNIQUE(track_id,position));
CREATE INDEX IF NOT EXISTS by_artist ON track_artists(artist_key);
CREATE TABLE IF NOT EXISTS tags(tag_key TEXT PRIMARY KEY, name TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS tag_sets(track_id TEXT PRIMARY KEY, edited INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS track_tags(
 track_id TEXT NOT NULL REFERENCES tag_sets(track_id) ON DELETE CASCADE,
 tag_key TEXT NOT NULL REFERENCES tags(tag_key),
 position INTEGER NOT NULL,
 PRIMARY KEY(track_id, tag_key), UNIQUE(track_id,position));
CREATE INDEX IF NOT EXISTS by_tag ON track_tags(tag_key);
CREATE TABLE IF NOT EXISTS playlist_tracks(
 playlist TEXT NOT NULL, track_id TEXT NOT NULL, PRIMARY KEY(playlist,track_id));
PRAGMA user_version=3;`

// Keep punctuation in band names such as AC/DC and Earth, Wind & Fire.
var separators = regexp.MustCompile(`(?i)[;\x00]|\s+(?:feat(?:uring)?|ft)\.?\s+`)

var genreSeparators = regexp.MustCompile(`[;\x00]`)

func normalizeNames(values []string, separator *regexp.Regexp) []string {
	names := []string{}
	seen := map[string]bool{}
	for _, raw := range values {
		parts := []string{raw}
		if separator != nil {
			parts = separator.Split(raw, -1)
		}
		for _, part := range parts {
			name := strings.Join(strings.Fields(part), " ")
			key := strings.ToLower(name)
			if key != "" && !seen[key] {
				names = append(names, name)
				seen[key] = true
			}
		}
	}
	return names
}

// The general tag reader returns only one value for repeated Vorbis comments.
func readLabels(f *os.File, artist, genre string) ([]string, []string) {
	var names, genres []string
	add := func(k, v string) {
		switch strings.ToUpper(k) {
		case "ARTIST":
			names = append(names, v)
		case "GENRE":
			genres = append(genres, v)
		}
	}
	r := io.NewSectionReader(f, 0, 32<<20)
	switch strings.ToLower(filepath.Ext(f.Name())) {
	case ".flac":
		if stream, err := flac.Parse(r); err == nil {
			for _, block := range stream.Blocks {
				if c, ok := block.Body.(*meta.VorbisComment); ok {
					for _, pair := range c.Tags {
						add(pair[0], pair[1])
					}
				}
			}
		}
	case ".ogg":
		if stream, err := oggvorbis.NewReader(io.LimitReader(r, 32<<20)); err == nil {
			for _, line := range stream.CommentHeader().Comments {
				k, v, _ := strings.Cut(line, "=")
				add(k, v)
			}
		}
	case ".mp3":
		if t, err := id3v2.ParseReader(r, id3v2.Options{Parse: true, ParseFrames: []string{"TPE1", "TCON"}}); err == nil {
			if t.Artist() != "" {
				names = append(names, t.Artist())
			}
			if strings.Contains(t.Genre(), "\x00") {
				genres = append(genres, t.Genre())
			}
		}
	}
	if len(names) == 0 {
		names = []string{artist}
	}
	if len(genres) == 0 {
		genres = []string{genre}
	}
	return normalizeNames(names, separators), normalizeNames(genres, genreSeparators)
}

// SQL identifiers are defined here, never supplied by the HTTP client.
type labelStore struct{ state, dictionary, links, key string }

var artists = labelStore{"credits", "artists", "track_artists", "artist_key"}
var tags = labelStore{"tag_sets", "tags", "track_tags", "tag_key"}

func (store labelStore) save(tx *sql.Tx, id string, names []string, edited bool) error {
	if _, err := tx.Exec("INSERT INTO "+store.state+" VALUES(?,?) ON CONFLICT(track_id) DO UPDATE SET edited=excluded.edited", id, edited); err != nil {
		return err
	}
	if _, err := tx.Exec("DELETE FROM "+store.links+" WHERE track_id=?", id); err != nil {
		return err
	}
	for pos, name := range names {
		key := strings.ToLower(name)
		if _, err := tx.Exec("INSERT INTO "+store.dictionary+" VALUES(?,?) ON CONFLICT("+store.key+") DO UPDATE SET name=excluded.name WHERE ?", key, name, edited); err != nil {
			return err
		}
		if _, err := tx.Exec("INSERT INTO "+store.links+" VALUES(?,?,?)", id, key, pos); err != nil {
			return err
		}
	}
	return nil
}

func (s *catalog) editLabels(store labelStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var names []string
		if json.NewDecoder(http.MaxBytesReader(w, r.Body, 16384)).Decode(&names) != nil || names == nil || len(names) > 100 {
			http.Error(w, "invalid labels", 400)
			return
		}
		id := r.PathValue("id")
		tx, err := s.db.Begin()
		if err != nil {
			fail(w, err)
			return
		}
		defer tx.Rollback()
		var one int
		if err = tx.QueryRow("SELECT 1 FROM files WHERE id=?", id).Scan(&one); err == sql.ErrNoRows {
			http.NotFound(w, r)
			return
		}
		if err == nil {
			err = store.save(tx, id, normalizeNames(names, nil), true)
		}
		if err == nil {
			err = tx.Commit()
		}
		if err != nil {
			fail(w, err)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}
