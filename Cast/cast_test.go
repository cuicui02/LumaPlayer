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
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/huin/goupnp/ssdp"
)

const loopback = "127.0.0.1"

type discoveryFixture struct{ t *testing.T }

func (f discoveryFixture) DoWithContext(req *http.Request, count int) ([]*http.Response, error) {
	s := searchSocket{lan: &net.IPNet{IP: net.ParseIP("192.168.1.4"), Mask: net.CIDRMask(24, 32)}}
	packet := []byte("HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.8:4000/TV/desc\r\nST: " +
		transport + "2\r\nUSN: uuid:test\r\n\r\n")
	if req.Method != "M-SEARCH" || req.Host != "239.255.255.250:1900" || count != 2 {
		f.t.Fatal("incorrect SSDP query")
	}
	if s.reply(req, packet, net.ParseIP("192.168.1.7")) != nil {
		f.t.Fatal("accepted mismatched host")
	}
	other := bytes.Replace(packet, []byte(transport+"2"), []byte("upnp:rootdevice"), 1)
	if s.reply(req, other, net.ParseIP("192.168.1.8")) != nil {
		f.t.Fatal("accepted another search target")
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
	<UDN>uuid:living-room</UDN><friendlyName>客厅 &amp; TV</friendlyName><serviceList>
	<service><serviceType>` + connection + `1</serviceType><controlURL>//192.168.1.7/cm</controlURL></service>
	<service><serviceType>` + rendering + `1</serviceType><controlURL>rc</controlURL><SCPDURL>rc.xml</SCPDURL></service>
	<service><serviceType>` + transport + `2</serviceType><controlURL>av</controlURL></service></serviceList>
	</device></deviceList></device></root>`
	list := parseDevices(strings.NewReader(data), loc, "192.168.1.4")
	if len(list) != 1 || list[0].Name != "客厅 & TV" || list[0].Control != "http://192.168.1.8:9000/av" {
		t.Fatal(list)
	}
	if d := list[0]; d.ID != "uuid:living-room" || d.Volume == nil || d.Volume.Info != "http://192.168.1.8:9000/rc.xml" || d.Formats != nil {
		t.Fatal("optional services", d)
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
	s, err := openStream(t.Context(), loopback, loopback, media{File: path}, nil)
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

func TestContentType(t *testing.T) {
	// Shortened from the list of a real TV. It has no video/mp2t.
	sink := parseSink("http-get:*:video/m2ts:*,http-get:*:video/x-matroska:*,http-get:*:VIDEO/mp2ts:DLNA.ORG_OP=01,http-get:*:video/mp4:*,")
	for _, c := range []struct {
		ext, mime string
		sink      []string
		listed    bool
	}{
		{".ts", "video/mp2ts", sink, true},
		{".m2ts", "video/m2ts", sink, true},
		{".mkv", "video/x-matroska", sink, true},
		{".mxf", "application/mxf", sink, false},
		{".ts", "video/mp2t", nil, true},
		{".mkv", "video/x-mkv", parseSink("http-get:*:video/x-mkv:*"), true},
		{".avi", "video/x-msvideo", parseSink("http-get:*:audio/mpeg:*,http-get:*:*:*"), true},
		{".txt", "", nil, false},
	} {
		if mime, listed := contentType(c.ext, c.sink); mime != c.mime || listed != c.listed {
			t.Error(c.ext, mime, listed)
		}
	}
}

func TestLatest(t *testing.T) {
	queue := make(chan command, 8)
	for i, action := range []string{"volume", "pause", "seek", "play", "volume"} {
		queue <- command{Action: action, Seq: i + 2}
	}
	var got []int
	for _, cmd := range latest(command{Action: "seek", Seq: 1}, queue) {
		got = append(got, cmd.Seq)
	}
	if !slices.Equal(got, []int{4, 5, 6}) {
		t.Fatal(got)
	}
	queue <- command{Action: "load", Seq: 9}
	if list := latest(command{Action: "seek", Seq: 8}, queue); len(list) != 1 || list[0].Seq != 9 {
		t.Fatal("a new file replaces older transport commands", list)
	}
}

// Behaves like a TV, plus the faults that a test switches on.
type mockTV struct {
	mu              sync.Mutex
	uri, state, pos string
	duration        float64
	volume, muted   string
	actions, media  []string
	hang            bool // Control requests fail while playback goes on.
	ignoreSeeks     int  // Accepted without any effect.
	refuseSeeks     int
	ignorePlays     int
	broken          bool // Reads the file but never plays it.
	ending          int  // Position reports left before it says STOPPED.
}

func (m *mockTV) count(action string) (n int) {
	for _, a := range m.actions {
		if a == action {
			n++
		}
	}
	return
}

func (m *mockTV) lock(f func()) {
	m.mu.Lock()
	defer m.mu.Unlock()
	f()
}

func (m *mockTV) device(url string) device {
	return device{Name: "Test", Address: loopback, Local: loopback, Control: url, Service: transport + "1",
		Volume: &service{rendering + "1", url, url + "/volume.xml"}, Formats: &service{connection + "1", url, ""}}
}

func (m *mockTV) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if r.URL.Path == "/volume.xml" {
		io.WriteString(w, `<scpd xmlns="urn:schemas-upnp-org:service-1-0"><serviceStateTable><stateVariable><name>Mute</name></stateVariable>
		<stateVariable><name>Volume</name><allowedValueRange><minimum>0</minimum><maximum>50</maximum></allowedValueRange></stateVariable></serviceStateTable></scpd>`)
		return
	}
	if m.hang {
		w.WriteHeader(503)
		return
	}
	kind, action, _ := strings.Cut(strings.Trim(r.Header.Get("Soapaction"), `"`), "#")
	m.actions = append(m.actions, action)
	var envelope struct {
		URI    string `xml:"Body>SetAVTransportURI>CurrentURI"`
		Meta   string `xml:"Body>SetAVTransportURI>CurrentURIMetaData"`
		Target string `xml:"Body>Seek>Target"`
		Volume string `xml:"Body>SetVolume>DesiredVolume"`
		Mute   string `xml:"Body>SetMute>DesiredMute"`
	}
	if xml.NewDecoder(r.Body).Decode(&envelope) != nil {
		w.WriteHeader(400)
		return
	}
	body := ""
	switch action {
	case "GetProtocolInfo":
		body = "<Sink>http-get:*:video/mp4:*,http-get:*:video/x-matroska:*</Sink>"
	case "GetVolume":
		body = "<CurrentVolume>" + m.volume + "</CurrentVolume>"
	case "GetMute":
		body = "<CurrentMute>" + m.muted + "</CurrentMute>"
	case "SetVolume":
		m.volume = envelope.Volume
	case "SetMute":
		m.muted = envelope.Mute
	case "SetAVTransportURI":
		m.uri, m.pos = envelope.URI, "00:00:00"
		m.media = append(m.media, m.uri)
		if !strings.Contains(envelope.Meta, m.uri) || !strings.HasPrefix(m.uri, "http://127.0.0.1:") {
			w.WriteHeader(400)
			return
		}
		m.duration = 0
		if _, rest, ok := strings.Cut(envelope.Meta, ` duration="`); ok {
			m.duration = *parseTime(rest[:strings.Index(rest, `"`)])
		}
	case "Play":
		if m.ignorePlays > 0 {
			m.ignorePlays--
			m.state = "STOPPED"
			break
		}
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
		if m.broken {
			m.state = "STOPPED"
		}
	case "Pause":
		m.state = "PAUSED_PLAYBACK"
	case "Stop":
		m.state = "STOPPED"
	case "Seek":
		if m.refuseSeeks > 0 {
			m.refuseSeeks--
			w.WriteHeader(500)
			io.WriteString(w, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><s:Fault><detail><UPnPError><errorCode>701</errorCode></UPnPError></detail></s:Fault></s:Body></s:Envelope>`)
			return
		}
		if m.ignoreSeeks > 0 {
			m.ignoreSeeks--
			break
		}
		m.pos = envelope.Target
		if m.duration > 0 && *parseTime(m.pos) >= m.duration-1 {
			m.ending = 2
		}
	case "GetTransportInfo":
		body = "<CurrentTransportState>" + m.state + "</CurrentTransportState>"
	case "GetPositionInfo":
		if m.ending > 0 {
			// A real TV clears its clock and address first and stops afterwards.
			body = "<TrackURI></TrackURI><RelTime>00:00:00</RelTime>"
			if m.ending--; m.ending == 0 {
				m.state = "STOPPED"
			}
			break
		}
		body = "<TrackURI>" + m.uri + "</TrackURI><RelTime>" + m.pos + "</RelTime>"
	}
	fmt.Fprintf(w, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:%sResponse xmlns:u="%s">%s</u:%sResponse></s:Body></s:Envelope>`, action, kind, body, action)
}

func startTV(t *testing.T, tv *mockTV) (device, context.Context, context.CancelFunc) {
	tv.volume, tv.muted = "20", "0"
	server := httptest.NewServer(tv)
	t.Cleanup(server.Close)
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	t.Cleanup(cancel)
	return tv.device(server.URL), ctx, cancel
}

const clip = "../Resources/Scene0.mp4"

func TestPlayback(t *testing.T) {
	tv := &mockTV{}
	d, ctx, cancel := startTV(t, tv)
	commands := make(chan command, 4)
	var levels []level
	step := 0
	err := cast(ctx, request{d, media{clip, "A & B", 3, 10}}, commands, func(e event) {
		if e.Volume != nil {
			levels = append(levels, *e.Volume)
			return
		}
		if e.Notice != "" || e.Position == nil {
			t.Fatal("unexpected update", e)
		}
		if e.Seq != step {
			return // Sent before the command took effect.
		}
		step++
		switch e.Seq {
		case 0:
			if e.State != "playing" || *e.Position != 3 {
				t.Fatal(e)
			}
			commands <- command{Action: "pause", Seq: 1}
		case 1:
			if e.State != "paused" {
				t.Fatal(e)
			}
			commands <- command{Action: "seek", Value: 7, Seq: 2}
		case 2:
			if *e.Position != 7 {
				t.Fatal("seek")
			}
			commands <- command{Action: "volume", Value: 80, Seq: 3}
		case 3:
			commands <- command{Action: "mute", Value: 1, Seq: 4}
		case 4:
			commands <- command{Action: "play", Seq: 5}
		case 5:
			if e.State != "playing" {
				t.Fatal(e)
			}
			cancel()
		}
	})
	if err != nil || step != 6 {
		t.Fatal(err, step)
	}
	// The mock TV counts to 50, so 80 is out of range.
	if !slices.Equal(levels, []level{{20, 50, false}, {50, 50, false}, {50, 50, true}}) {
		t.Fatal("volume", levels)
	}
	tv.mu.Lock()
	defer tv.mu.Unlock()
	if tv.state != "STOPPED" || tv.volume != "50" || tv.muted != "1" {
		t.Fatal(tv.state, tv.volume, tv.muted, tv.actions)
	}
	if tv.pos != "00:00:07" || tv.count("Seek") != 2 {
		t.Fatal("unexpected seeks", tv.actions)
	}
	if resp, err := http.Get(tv.uri); err == nil {
		resp.Body.Close()
		t.Fatal("stale URL")
	}
}

func TestEpisodes(t *testing.T) {
	tv := &mockTV{}
	d, ctx, cancel := startTV(t, tv)
	commands := make(chan command, 4)
	var got []string
	err := cast(ctx, request{d, media{clip, "1", 0, 10}}, commands, func(e event) {
		if e.State == "" {
			return
		}
		mark := fmt.Sprint(e.State, e.Seq)
		if len(got) > 0 && got[len(got)-1] == mark {
			return
		}
		got = append(got, mark)
		switch mark {
		case "playing0": // Switch by hand while the first file plays.
			commands <- command{Action: "load", Seq: 1, media: media{"../Resources/Scene1.mp4", "2", 4, 10}}
		case "playing1":
			tv.lock(func() {
				if tv.count("Stop") != 0 || tv.pos != "00:00:04" {
					t.Error("switching must not stop the TV", tv.actions)
				}
			})
			commands <- command{Action: "seek", Value: 9.5, Seq: 2}
		case "ended2": // Then let the second one run out.
			if resp, err := http.Get(tv.media[1]); err == nil {
				resp.Body.Close()
				t.Error("finished file is still shared")
			}
			commands <- command{Action: "load", Seq: 3, media: media{"../Resources/Scene2.mp4", "3", 0, 10}}
		case "playing3":
			cancel()
		}
	})
	if err != nil || !slices.Contains(got, "ended2") || got[len(got)-1] != "playing3" {
		t.Fatal(err, got)
	}
	if len(tv.media) != 3 || tv.count("Stop") != 1 || tv.state != "STOPPED" {
		t.Fatal(tv.media, tv.actions)
	}
	for _, uri := range tv.media {
		if resp, err := http.Get(uri); err == nil {
			resp.Body.Close()
			t.Fatal("stale URL")
		}
	}
}

func TestResume(t *testing.T) {
	for name, c := range map[string]struct {
		tv     *mockTV
		seeks  int
		notice bool
	}{
		"refused until decoding": {&mockTV{refuseSeeks: 3}, 4, false},
		"ignored once":           {&mockTV{ignoreSeeks: 1}, 2, false},
		"unsupported":            {&mockTV{refuseSeeks: 99}, 5, true},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			d, ctx, cancel := startTV(t, c.tv)
			notice := false
			err := cast(ctx, request{d, media{clip, "", 6, 10}}, nil, func(e event) {
				if e.State == "" {
					return
				}
				if e.Notice != "" {
					notice = true
				}
				if want := 6.0; !notice && *e.Position != want {
					t.Error("position jumped back to", *e.Position)
				}
				c.tv.lock(func() {
					if notice || c.tv.pos == "00:00:06" {
						cancel()
					}
				})
			})
			if err != nil || notice != c.notice || c.tv.count("Seek") != c.seeks {
				t.Fatal(err, notice, c.tv.actions)
			}
		})
	}
}

func TestClearedClock(t *testing.T) {
	for name, c := range map[string]struct{ clock, state string }{
		"stopped with the remote": {"00:00:40", "stopped"},
		"played to the end":       {"00:01:38", "ended"},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			tv := &mockTV{}
			d, ctx, cancel := startTV(t, tv)
			reached := false
			last := ""
			err := cast(ctx, request{d, media{clip, "", 0, 100}}, nil, func(e event) {
				if e.State == "" {
					return
				}
				last = e.State
				switch {
				case e.State == "ended":
					cancel()
				case e.State != "playing":
				case !reached:
					reached = true
					tv.lock(func() { tv.pos = c.clock })
				case *e.Position != *parseTime(c.clock):
					t.Error("lost the position", *e.Position)
				default:
					tv.lock(func() { tv.ending = 2 })
				}
			})
			if err != nil || last != c.state {
				t.Fatal(err, last)
			}
		})
	}
}

// Pressing replay on the TV also returns the clock to zero.
func TestReplay(t *testing.T) {
	t.Parallel()
	tv := &mockTV{}
	d, ctx, cancel := startTV(t, tv)
	reports := 0
	err := cast(ctx, request{d, media{clip, "", 0, 100}}, nil, func(e event) {
		if e.State != "playing" {
			return
		}
		reports++
		switch reports {
		case 1:
			tv.lock(func() { tv.pos = "00:00:40" })
		case 2:
			tv.lock(func() { tv.pos = "00:00:00" })
			time.AfterFunc(1500*time.Millisecond, func() { tv.lock(func() { tv.pos = "00:00:02" }) })
		case 3:
			if *e.Position != 2 {
				t.Error("position", *e.Position)
			}
			cancel()
		}
	})
	if err != nil || reports != 3 {
		t.Fatal(err, reports)
	}
}

func TestInterruption(t *testing.T) {
	t.Parallel()
	tv := &mockTV{}
	d, ctx, cancel := startTV(t, tv)
	waiting := false
	err := cast(ctx, request{d, media{clip, "", 0, 10}}, nil, func(e event) {
		switch e.State {
		case "playing":
			if waiting {
				cancel()
				return
			}
			tv.lock(func() { tv.hang = true })
		case "reconnecting":
			if !waiting {
				waiting = true
				time.AfterFunc(3*time.Second, func() { tv.lock(func() { tv.hang = false }) })
			}
		}
	})
	if err != nil || !waiting || ctx.Err() != context.Canceled {
		t.Fatal("did not recover", err)
	}
}

func TestStartRetry(t *testing.T) {
	t.Run("sleeping", func(t *testing.T) {
		t.Parallel()
		tv := &mockTV{ignorePlays: 1}
		d, ctx, cancel := startTV(t, tv)
		err := cast(ctx, request{d, media{File: clip}}, nil, func(e event) {
			if e.State == "playing" {
				cancel()
			}
		})
		if err != nil || tv.count("Play") != 2 || ctx.Err() != context.Canceled {
			t.Fatal(err, tv.actions)
		}
	})
	t.Run("unsupported", func(t *testing.T) {
		t.Parallel()
		tv := &mockTV{broken: true}
		d, ctx, _ := startTV(t, tv)
		err := cast(ctx, request{d, media{File: clip}}, nil, func(e event) { t.Error("unexpected event", e) })
		if err != errFormat || tv.count("Play") != 2 {
			t.Fatal(err, tv.actions)
		}
	})
}

// Drives the whole player when LUMA_CAST_TEST_APP names a test build.
func TestPlayer(t *testing.T) {
	app := os.Getenv("LUMA_CAST_TEST_APP")
	if app == "" {
		t.Skip("no test build")
	}
	tv := &mockTV{}
	d, ctx, _ := startTV(t, tv)
	bin, _ := filepath.Abs(app)
	out, err := exec.CommandContext(ctx, bin, "--cast-test", d.Control).CombinedOutput()
	t.Log(string(out))
	tv.mu.Lock()
	defer tv.mu.Unlock()
	if err != nil || !bytes.Contains(out, []byte("PASS cast handoff")) || bytes.Contains(out, []byte("FAIL ")) {
		t.Fatal(err, "integration", tv.actions)
	}
	if tv.state != "STOPPED" || tv.volume != "26" || tv.muted != "0" || len(tv.media) != 2 {
		t.Fatal(tv.state, tv.volume, tv.muted, tv.media, tv.actions)
	}
}

func TestCancelledSetup(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	var shared string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var envelope struct {
			URI string `xml:"Body>SetAVTransportURI>CurrentURI"`
		}
		xml.NewDecoder(r.Body).Decode(&envelope)
		shared = envelope.URI
		cancel()
	}))
	d := device{Address: loopback, Local: loopback, Control: server.URL, Service: transport + "1"}
	cast(ctx, request{d, media{File: clip}}, nil, func(event) { t.Error("unexpected event") })
	server.Close()
	if shared == "" {
		t.Fatal("missing media request")
	}
	if resp, err := http.Get(shared); err == nil {
		resp.Body.Close()
		t.Fatal("shared after cancellation")
	}
}

func TestOtherPlayback(t *testing.T) {
	tv := &mockTV{uri: "http://127.0.0.1/another.mp4", state: "PLAYING"}
	server := httptest.NewServer(tv)
	defer server.Close()
	controller, err := newTV(device{Address: loopback, Local: loopback}, service{Type: transport + "1", Control: server.URL})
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
