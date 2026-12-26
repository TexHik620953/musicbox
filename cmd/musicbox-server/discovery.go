package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/url"
	"time"

	"github.com/skip2/go-qrcode"
)

func archiveURL(raw string) (string, error) {
	u, err := url.Parse(raw)
	if err != nil || len(raw) > 320 || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || (u.Path != "" && u.Path != "/") || u.RawQuery != "" || u.Fragment != "" {
		return "", errors.New("set public_url to an HTTPS origin such as https://music.example.org:48200")
	}
	return "https://" + u.Host, nil
}

func (s *catalog) issueQR(name string) error {
	token, err := s.pair(name)
	if err != nil {
		return err
	}
	link := "musicbox-archive://" + s.cfg.PublicURL[len("https://"):] + "#" + token
	code, err := qrcode.New(link, qrcode.Medium)
	if err != nil {
		// The key must remain recoverable even on terminals without QR support.
		fmt.Println(token)
		return err
	}
	// Light block characters form the quiet zone on a dark terminal.
	fmt.Print(code.ToSmallString(false))
	return nil
}

// The public origin is an untrusted hint. Clients still need HTTPS and a
// separately issued credential; never advertise an invite or device key.
func advertise(ctx context.Context, origin string) {
	packet, _ := json.Marshal(map[string]any{"musicbox": 1, "archive": origin})
	dest := &net.UDPAddr{IP: net.IPv4(239, 255, 48, 201), Port: 48201}
	tick := time.NewTicker(4 * time.Second)
	defer tick.Stop()
	for {
		if conn, e := net.DialUDP("udp4", nil, dest); e == nil {
			_, _ = conn.Write(packet)
			conn.Close()
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
}
