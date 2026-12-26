package main

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/dhowden/tag"
	"gopkg.in/yaml.v3"
	_ "modernc.org/sqlite"
)

type config struct {
	Listen, Data, Library, Cert, Key string
	Sources                          []string
	PublicURL                        string `yaml:"public_url"`
	Discovery                        bool
}
type catalog struct {
	db  *sql.DB
	cfg config
	mu  sync.Mutex
}
type track struct {
	ID, Name, Title, Artist, Album string
	Artists                        []string
	Edited                         bool
	Tags                           []string
	TagsEdited                     bool
	Size                           int64
	CoverHash                      string `json:",omitempty"`
	CoverSize                      int64  `json:",omitempty"`
	VideoHash                      string `json:",omitempty"`
	VideoSize                      int64  `json:",omitempty"`
}

func open(c config) (*catalog, error) {
	for _, dir := range []string{c.Data, c.Library} {
		if err := os.MkdirAll(dir, 0700); err != nil {
			return nil, err
		}
	}
	db, e := sql.Open("sqlite", filepath.Join(c.Data, "catalog.db"))
	if e != nil {
		return nil, e
	}
	db.SetMaxOpenConns(1)
	_, e = db.Exec(`PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000;
CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY,id TEXT,size INTEGER,mtime INTEGER,name TEXT,title TEXT,artist TEXT,album TEXT);
CREATE TABLE IF NOT EXISTS devices(name TEXT PRIMARY KEY, token_hash BLOB NOT NULL UNIQUE);
CREATE TABLE IF NOT EXISTS attachments(track_id TEXT NOT NULL, kind TEXT NOT NULL, hash TEXT NOT NULL, size INTEGER NOT NULL, PRIMARY KEY(track_id,kind));
CREATE INDEX IF NOT EXISTS hashes ON files(id);` + artistSchema)
	if e != nil {
		db.Close()
		return nil, e
	}
	return &catalog{db: db, cfg: c}, nil
}
func audio(name string) bool {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".mp3", ".flac", ".wav", ".ogg", ".opus", ".m4a", ".aac", ".alac", ".aiff":
		return true
	}
	return false
}
func (s *catalog) index(path, id, name string) error {
	f, e := os.Open(path)
	if e != nil {
		return e
	}
	defer f.Close()
	info, e := f.Stat()
	if e != nil {
		return e
	}
	if id == "" {
		var oldName, oldID string
		var indexed bool
		err := s.db.QueryRow(`SELECT name,id, EXISTS(
			SELECT 1 FROM credits JOIN tag_sets USING(track_id) WHERE track_id=files.id
		) FROM files WHERE path=? AND size=? AND mtime=?`, path, info.Size(), info.ModTime().UnixNano()).Scan(&oldName, &oldID, &indexed)
		if err == nil {
			if indexed {
				return nil
			}
			// Only the metadata schema changed. Reuse the known content hash.
			name = oldName
			id = oldID
		} else if err == sql.ErrNoRows {
			h := sha256.New()
			if _, e = io.Copy(h, f); e != nil {
				return e
			}
			id = hex.EncodeToString(h.Sum(nil))
			if _, e = f.Seek(0, 0); e != nil {
				return e
			}
		} else {
			return err
		}
	}
	title, artist, album, genre := strings.TrimSuffix(name, filepath.Ext(name)), "", "", ""
	if m, err := tag.ReadFrom(f); err == nil {
		if m.Title() != "" {
			title = m.Title()
		}
		artist = m.Artist()
		album = m.Album()
		genre = m.Genre()
	}
	names, genres := readLabels(f, artist, genre)
	tx, e := s.db.Begin()
	if e != nil {
		return e
	}
	defer tx.Rollback()
	if _, e = tx.Exec("INSERT OR REPLACE INTO files VALUES(?,?,?,?,?,?,?,?)", path, id, info.Size(), info.ModTime().UnixNano(), name, title, artist, album); e != nil {
		return e
	}
	for store, labels := range map[labelStore][]string{artists: names, tags: genres} {
		var indexed bool
		if e = tx.QueryRow("SELECT EXISTS(SELECT 1 FROM "+store.state+" WHERE track_id=?)", id).Scan(&indexed); e != nil {
			return e
		}
		if !indexed {
			if e = store.save(tx, id, labels, false); e != nil {
				return e
			}
		}
	}
	return tx.Commit()
}
func (s *catalog) scan() {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, root := range append([]string{s.cfg.Library}, s.cfg.Sources...) {
		err := filepath.WalkDir(root, func(p string, d os.DirEntry, e error) error {
			if e != nil {
				log.Println(e)
				return nil
			}
			if d.Type().IsRegular() && audio(p) {
				if e = s.index(p, "", d.Name()); e != nil {
					log.Println(e)
				}
			}
			return nil
		})
		if err != nil {
			log.Println(err)
		}
	}
	rows, e := s.db.Query("SELECT path FROM files")
	if e != nil {
		log.Println(e)
		return
	}
	var missing []string
	for rows.Next() {
		var p string
		if rows.Scan(&p) == nil {
			if _, e = os.Lstat(p); errors.Is(e, os.ErrNotExist) {
				missing = append(missing, p)
			}
		}
	}
	rows.Close()
	for _, p := range missing {
		if _, e = s.db.Exec("DELETE FROM files WHERE path=?", p); e != nil {
			log.Println(e)
		}
	}
}
func fail(w http.ResponseWriter, e error) { log.Println(e); http.Error(w, "storage error", 500) }
func (s *catalog) handler(token string) http.Handler {
	m := http.NewServeMux()
	m.HandleFunc("GET /tracks", func(w http.ResponseWriter, r *http.Request) {
		rows, e := s.db.Query(`SELECT f.id,name,title,album,f.size,c.edited,
		(SELECT json_group_array(a.name ORDER BY ta.position) FROM track_artists ta JOIN artists a USING(artist_key) WHERE ta.track_id=f.id),
		ts.edited,(SELECT json_group_array(t.name ORDER BY tt.position) FROM track_tags tt JOIN tags t USING(tag_key) WHERE tt.track_id=f.id),
		coalesce(art.hash,''),coalesce(art.size,0),coalesce(clip.hash,''),coalesce(clip.size,0)
		FROM files f JOIN credits c ON c.track_id=f.id JOIN tag_sets ts ON ts.track_id=f.id
		LEFT JOIN attachments art ON art.track_id=f.id AND art.kind='cover'
		LEFT JOIN attachments clip ON clip.track_id=f.id AND clip.kind='video'
		GROUP BY f.id ORDER BY title COLLATE NOCASE`)
		if e != nil {
			fail(w, e)
			return
		}
		defer rows.Close()
		list := []track{}
		for rows.Next() {
			var t track
			var names, labels []byte
			if e = rows.Scan(&t.ID, &t.Name, &t.Title, &t.Album, &t.Size, &t.Edited, &names, &t.TagsEdited, &labels,
				&t.CoverHash, &t.CoverSize, &t.VideoHash, &t.VideoSize); e != nil {
				fail(w, e)
				return
			}
			if e = json.Unmarshal(names, &t.Artists); e != nil {
				fail(w, e)
				return
			}
			t.Artist = strings.Join(t.Artists, "; ")
			if e = json.Unmarshal(labels, &t.Tags); e != nil {
				fail(w, e)
				return
			}
			if t.CoverSize > 0 && !s.hasAttachment(t.ID, "cover", t.CoverSize) {
				t.CoverHash, t.CoverSize = "", 0
			}
			if t.VideoSize > 0 && !s.hasAttachment(t.ID, "video", t.VideoSize) {
				t.VideoHash, t.VideoSize = "", 0
			}
			list = append(list, t)
		}
		if e = rows.Err(); e != nil {
			fail(w, e)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("X-MusicBox-Attachments", "1")
		json.NewEncoder(w).Encode(list)
	})
	m.HandleFunc("GET /tracks/{id}", func(w http.ResponseWriter, r *http.Request) {
		var p string
		if s.db.QueryRow("SELECT path FROM files WHERE id=?", r.PathValue("id")).Scan(&p) != nil {
			http.NotFound(w, r)
			return
		}
		info, e := os.Lstat(p)
		if e != nil || !info.Mode().IsRegular() {
			http.NotFound(w, r)
			return
		}
		http.ServeFile(w, r, p)
	})
	m.HandleFunc("PUT /tracks/{id}", s.upload)
	for _, kind := range []string{"cover", "video"} {
		m.HandleFunc("GET /tracks/{id}/"+kind, func(w http.ResponseWriter, r *http.Request) {
			id := r.PathValue("id")
			var size int64
			err := s.db.QueryRow(`SELECT size FROM attachments WHERE track_id=? AND kind=?
				AND EXISTS (SELECT 1 FROM files WHERE id=?)`, id, kind, id).Scan(&size)
			if err != nil || !s.hasAttachment(id, kind, size) {
				http.NotFound(w, r)
				return
			}
			w.Header().Set("Content-Type", "application/octet-stream")
			http.ServeFile(w, r, s.attachmentPath(id, kind))
		})
		m.HandleFunc("PUT /tracks/{id}/"+kind, func(w http.ResponseWriter, r *http.Request) {
			s.uploadAttachment(w, r, kind)
		})
	}
	m.HandleFunc("PUT /tracks/{id}/artists", s.editLabels(artists))
	m.HandleFunc("PUT /tracks/{id}/tags", s.editLabels(tags))
	m.HandleFunc("PUT /playlists", s.syncPlaylists)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !s.authorized(r.Header.Get("Authorization"), token) {
			http.Error(w, "unauthorized", 401)
			return
		}
		m.ServeHTTP(w, r)
	})
}
func (s *catalog) upload(w http.ResponseWriter, r *http.Request) {
	id, name := r.PathValue("id"), r.URL.Query().Get("name")
	if _, e := hex.DecodeString(id); e != nil || len(id) != 64 || !audio(name) || strings.ContainsAny(name, "/\\\x00") || len(name) > 240 {
		http.Error(w, "invalid file", 400)
		return
	}
	s.receiveFile(w, r, id, 1<<30, func(tmp string, _ int64) {
		var one int
		e := s.db.QueryRow("SELECT 1 FROM files WHERE id=?", id).Scan(&one)
		if e == nil {
			w.WriteHeader(204)
			return
		}
		if e != sql.ErrNoRows {
			fail(w, e)
			return
		}
		p := filepath.Join(s.cfg.Library, id+strings.ToLower(filepath.Ext(name)))
		if e = os.Link(tmp, p); e != nil {
			fail(w, e)
			return
		}
		if e = s.index(p, id, name); e != nil {
			os.Remove(p)
			fail(w, e)
			return
		}
		w.WriteHeader(201)
	})
}

func (s *catalog) receiveFile(w http.ResponseWriter, r *http.Request, hash string, limit int64, commit func(string, int64)) {
	f, e := os.CreateTemp(s.cfg.Library, ".incoming-")
	if e != nil {
		fail(w, e)
		return
	}
	defer os.Remove(f.Name())
	h := sha256.New()
	n, e := io.Copy(io.MultiWriter(f, h), http.MaxBytesReader(w, r.Body, limit))
	closeErr := f.Close()
	if e != nil {
		http.Error(w, "upload failed", 400)
		return
	}
	if closeErr != nil {
		fail(w, closeErr)
		return
	}
	if n == 0 || hex.EncodeToString(h.Sum(nil)) != hash {
		http.Error(w, "checksum", 422)
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	commit(f.Name(), n)
}
func main() {
	path := flag.String("config", "config.yaml", "YAML config")
	pair := flag.String("pair", "", "issue an access key for a new device")
	qr := flag.Bool("qr", false, "print a scannable archive key with --pair (requires public_url)")
	revoke := flag.String("revoke", "", "revoke a device by name")
	list := flag.Bool("devices", false, "list paired devices")
	flag.Parse()
	b, e := os.ReadFile(*path)
	if e != nil {
		log.Fatal(e)
	}
	var c config
	if e = yaml.Unmarshal(b, &c); e != nil {
		log.Fatal(e)
	}
	if *qr && *pair == "" {
		log.Fatal("--qr requires --pair")
	}
	if c.Discovery || *qr {
		c.PublicURL, e = archiveURL(c.PublicURL)
		if e != nil {
			log.Fatal(e)
		}
	}
	s, e := open(c)
	if e != nil {
		log.Fatal(e)
	}
	defer s.db.Close()
	if *pair != "" || *revoke != "" || *list {
		if *qr {
			if e = s.issueQR(*pair); e != nil {
				log.Fatal(e)
			}
			return
		}
		if e = s.manage(*pair, *revoke); e != nil {
			log.Fatal(e)
		}
		return
	}
	token := os.Getenv("MUSICBOX_TOKEN")
	if token != "" && len(token) < 32 {
		log.Fatal("MUSICBOX_TOKEN must be empty or 32+ characters")
	}
	host, _, e := net.SplitHostPort(c.Listen)
	if e != nil {
		log.Fatal(e)
	}
	if !net.ParseIP(host).IsLoopback() && (c.Cert == "" || c.Key == "") {
		log.Fatal("TLS required outside loopback")
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	s.scan()
	if c.Discovery {
		go advertise(ctx, c.PublicURL)
	}
	srv := http.Server{Addr: c.Listen, Handler: s.handler(token), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 30 * time.Minute}
	go func() {
		log.Println("listening", c.Listen)
		var err error
		if c.Cert != "" {
			err = srv.ListenAndServeTLS(c.Cert, c.Key)
		} else {
			err = srv.ListenAndServe()
		}
		if !errors.Is(err, http.ErrServerClosed) {
			log.Fatal(err)
		}
	}()
	t := time.NewTicker(time.Minute)
	defer t.Stop()
	for {
		select {
		case <-t.C:
			s.scan()
		case <-ctx.Done():
			timeout, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			if e = srv.Shutdown(timeout); e != nil {
				log.Println(e)
			}
			return
		}
	}
}
