package main

import (
	"bytes"
	"context"
	"encoding/xml"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/huin/goupnp/ssdp"
)

const loopback = "127.0.0.1"

type discoveryFixture struct{ t *testing.T }

func (f discoveryFixture) DoWithContext(req *http.Request, count int) ([]*http.Response, error) {
	s := searchSocket{&net.IPNet{IP: net.ParseIP("192.168.1.4"), Mask: net.CIDRMask(24, 32)}}
	packet := []byte("HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.8:4000/TV/desc\r\nST: " +
		transport + "2\r\nUSN: uuid:test\r\n\r\n")
	if req.Method != "M-SEARCH" || req.Host != "239.255.255.250:1900" || count != 2 {
		f.t.Fatal("incorrect SSDP query")
	}
	if s.reply(req, packet, net.ParseIP("192.168.1.7")) != nil {
		f.t.Fatal("accepted mismatched host")
	}
	response := s.reply(req, packet, net.ParseIP("192.168.1.8"))
	if response == nil {
		f.t.Fatal("discarded matching device")
	}
	return []*http.Response{response, response}, nil
}

func TestSSDP(t *testing.T) {
	list, err := ssdp.RawSearch(context.Background(), discoveryFixture{t}, transport+"1", 2)
	if err != nil || len(list) != 1 {
		t.Fatal("SSDP version negotiation and deduplication", err, len(list))
	}
}

func TestDevices(t *testing.T) {
	loc, _ := url.Parse("http://192.168.1.8:4000/TV/desc")
	data := `<root><URLBase>http://192.168.1.8:9000/</URLBase><device><deviceList><device>
	<friendlyName>客厅 &amp; TV</friendlyName><serviceList>
	<service><serviceType>` + transport + `2</serviceType><controlURL>av</controlURL></service></serviceList>
	</device></deviceList></device></root>`
	list := parseDevices(strings.NewReader(data), loc, "192.168.1.4")
	if len(list) != 1 || list[0].Name != "客厅 & TV" || list[0].Control != "http://192.168.1.8:9000/av" {
		t.Fatal(list)
	}
	for _, ref := range []string{"http://127.0.0.1/", "file:///tmp/file", "//192.168.1.7/path", "http://foo@192.168.1.8/", "http://example.com/"} {
		if endpoint(loc, ref, loc.Hostname()) != nil {
			t.Fatal("untrusted endpoint accepted", ref)
		}
	}
	if parseTime("NOT_IMPLEMENTED") != nil || parseTime("00:00:NaN") != nil || *parseTime("01:12:03.50") != 4323.5 {
		t.Fatal("time")
	}
}

func TestOriginal(t *testing.T) {
	path := os.Getenv("LUMA_CAST_VIDEO")
	if path == "" {
		path = "../Resources/Scene0.mp4"
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	s, err := openStream(loopback, loopback, path)
	if err != nil {
		t.Fatal(err)
	}
	defer s.close()
	n := len(data)
	check := func(method, span string, status int, want []byte) {
		req, _ := http.NewRequest(method, s.uri, nil)
		if span != "" {
			req.Header.Set("Range", span)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Error(err)
			return
		}
		defer resp.Body.Close()
		got, err := io.ReadAll(resp.Body)
		if err != nil || resp.StatusCode != status || status < 400 && (!bytes.Equal(want, got) || resp.Header.Get("Accept-Ranges") != "bytes" || resp.Header.Get("contentFeatures.dlna.org") != features) {
			t.Errorf("invalid %s %s: %d %v, received %d bytes", method, span, resp.StatusCode, err, len(got))
		}
	}
	check("HEAD", "", 200, nil)
	if s.requested.Load() {
		t.Fatal("HEAD must not confirm playback")
	}
	check("GET", "", 200, data)
	check("GET", "bytes=0-1023", 206, data[:1024])
	check("GET", "bytes=-4096", 206, data[n-4096:])
	check("GET", fmt.Sprintf("bytes=%d-", n), 416, nil)
	var wg sync.WaitGroup
	for i := 1; i < 9; i++ {
		start := n * i / 10
		wg.Go(func() { check("GET", fmt.Sprintf("bytes=%d-%d", start, start+4095), 206, data[start:start+4096]) })
	}
	wg.Wait()
	for _, r := range []*http.Request{httptest.NewRequest("GET", s.uri, nil), httptest.NewRequest("GET", s.uri+"/other", nil)} {
		if r.URL.Path != s.path {
			r.RemoteAddr = loopback + ":1000"
		}
		w := httptest.NewRecorder()
		s.ServeHTTP(w, r)
		if w.Code != 404 {
			t.Fatal("wrong peer or path")
		}
	}
	t.Logf("verified %d bytes, full file and concurrent ranges", n)
	s.close()
	if resp, err := http.Get(s.uri); err == nil {
		resp.Body.Close()
		t.Fatal("media still accessible")
	}
}

type mockTV struct {
	mu              sync.Mutex
	uri, state, pos string
	actions         []string
}

func (m *mockTV) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	m.mu.Lock()
	defer m.mu.Unlock()
	action := strings.TrimSuffix(strings.Split(r.Header.Get("Soapaction"), "#")[1], `"`)
	m.actions = append(m.actions, action)
	var envelope struct {
		URI    string `xml:"Body>SetAVTransportURI>CurrentURI"`
		Meta   string `xml:"Body>SetAVTransportURI>CurrentURIMetaData"`
		Target string `xml:"Body>Seek>Target"`
	}
	if xml.NewDecoder(r.Body).Decode(&envelope) != nil {
		w.WriteHeader(400)
		return
	}
	body := ""
	switch action {
	case "SetAVTransportURI":
		m.uri = envelope.URI
		if !strings.Contains(envelope.Meta, m.uri) || !strings.HasPrefix(m.uri, "http://127.0.0.1:") {
			w.WriteHeader(400)
			return
		}
	case "Play":
		m.state = "PLAYING"
		req, _ := http.NewRequest("GET", m.uri, nil)
		req.Header.Set("Range", "bytes=0-255")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			w.WriteHeader(500)
			return
		}
		defer resp.Body.Close()
		if resp.StatusCode != 206 {
			w.WriteHeader(500)
			return
		}
	case "Pause":
		m.state = "PAUSED_PLAYBACK"
	case "Stop":
		m.state = "STOPPED"
	case "Seek":
		m.pos = envelope.Target
	case "GetTransportInfo":
		body = "<CurrentTransportState>" + m.state + "</CurrentTransportState>"
	case "GetPositionInfo":
		body = "<TrackURI>" + m.uri + "</TrackURI><RelTime>" + m.pos + "</RelTime>"
	}
	fmt.Fprintf(w, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:%sResponse xmlns:u="%s1">%s</u:%sResponse></s:Body></s:Envelope>`, action, transport, body, action)
}

func TestPlayback(t *testing.T) {
	tv := &mockTV{pos: "00:00:00"}
	server := httptest.NewServer(tv)
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	if app := os.Getenv("LUMA_CAST_TEST_APP"); app != "" {
		bin, _ := filepath.Abs(app)
		out, err := exec.CommandContext(ctx, bin, "--cast-test", server.URL).CombinedOutput()
		t.Log(string(out))
		if err != nil || !bytes.Contains(out, []byte("PASS cast handoff")) || bytes.Contains(out, []byte("FAIL ")) {
			tv.mu.Lock()
			defer tv.mu.Unlock()
			t.Fatal(err, "integration", tv.actions)
		}
	} else {
		d := device{"Test", loopback, loopback, server.URL, transport + "1"}
		r := request{d, "../Resources/Scene0.mp4", "A & B", 3, 10}
		commands := make(chan command, 1)
		step := 0
		err := cast(ctx, r, commands, func(e event) {
			if e.Notice != "" || e.Position == nil {
				t.Fatal("unexpected update", e)
			}
			switch step {
			case 0:
				if e.State != "playing" || *e.Position != 3 {
					t.Fatal(e)
				}
				commands <- command{"pause", 0}
			case 1:
				if e.State != "paused" {
					t.Fatal(e)
				}
				commands <- command{"seek", 7}
			case 2:
				if *e.Position != 7 {
					t.Fatal("seek")
				}
				commands <- command{"play", 0}
			case 3:
				if e.State != "playing" {
					t.Fatal(e)
				}
				cancel()
			}
			step++
		})
		if err != nil || step != 4 {
			t.Fatal(err, step)
		}
	}
	tv.mu.Lock()
	defer tv.mu.Unlock()
	if tv.state != "STOPPED" {
		t.Fatal(tv.actions)
	}
	if tv.pos != "00:00:07" || strings.Count(strings.Join(tv.actions, ","), "Seek") != 2 {
		t.Fatal("unexpected seeks", tv.actions)
	}
	if resp, err := http.Get(tv.uri); err == nil {
		resp.Body.Close()
		t.Fatal("stale URL")
	}
}

func TestCancelledSetup(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	var media string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var envelope struct {
			URI string `xml:"Body>SetAVTransportURI>CurrentURI"`
		}
		xml.NewDecoder(r.Body).Decode(&envelope)
		media = envelope.URI
		cancel()
	}))
	d := device{"Test", loopback, loopback, server.URL, transport + "1"}
	cast(ctx, request{Device: d, File: "../Resources/Scene0.mp4"}, nil, func(event) { t.Error("unexpected event") })
	server.Close()
	if media == "" {
		t.Fatal("missing media request")
	}
	if resp, err := http.Get(media); err == nil {
		resp.Body.Close()
		t.Fatal("shared after cancellation")
	}
}

func TestOtherPlayback(t *testing.T) {
	tv := &mockTV{uri: "http://127.0.0.1/another.mp4", state: "PLAYING"}
	server := httptest.NewServer(tv)
	defer server.Close()
	controller, err := newTV(device{"Test", loopback, loopback, server.URL, transport + "1"})
	if err != nil {
		t.Fatal(err)
	}
	controller.stop("http://127.0.0.1/original.mp4")
	tv.mu.Lock()
	defer tv.mu.Unlock()
	if tv.state != "PLAYING" {
		t.Fatal("stopped another sender's playback")
	}
}
