package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"fmt"
	"strings"
)

func (s *catalog) pair(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 128 || strings.ContainsAny(name, "\r\n\t") {
		return "", fmt.Errorf("invalid device name")
	}
	var secret [32]byte
	if _, err := rand.Read(secret[:]); err != nil {
		return "", err
	}
	token := base64.RawURLEncoding.EncodeToString(secret[:])
	hash := sha256.Sum256([]byte(token))
	_, err := s.db.Exec("INSERT INTO devices(name,token_hash) VALUES(?,?)", name, hash[:])
	return token, err
}
func (s *catalog) authorized(header, master string) bool {
	key, ok := strings.CutPrefix(header, "Bearer ")
	if !ok || key == "" {
		return false
	}
	if master != "" && subtle.ConstantTimeCompare([]byte(key), []byte(master)) == 1 {
		return true
	}
	hash := sha256.Sum256([]byte(key))
	var one int
	return s.db.QueryRow("SELECT 1 FROM devices WHERE token_hash=?", hash[:]).Scan(&one) == nil
}

func (s *catalog) manage(pair, revoke string) error {
	if pair != "" {
		token, err := s.pair(pair)
		if err == nil {
			fmt.Println(token)
		}
		return err
	}
	if revoke != "" {
		result, err := s.db.Exec("DELETE FROM devices WHERE name=?", revoke)
		if err != nil {
			return err
		}
		if n, _ := result.RowsAffected(); n == 0 {
			return fmt.Errorf("unknown device: %q", revoke)
		}
		return nil
	}
	rows, err := s.db.Query("SELECT name FROM devices ORDER BY name")
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var name string
		if err = rows.Scan(&name); err != nil {
			return err
		}
		fmt.Printf("%q\n", name)
	}
	return rows.Err()
}
