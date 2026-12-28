// Luma starts a short-lived discovery process or one process per cast. EOF on
// the private input pipe also tears down sharing if the player exits abruptly.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/huin/goupnp/soap"
)

type media struct {
	File, Title        string
	Position, Duration float64
}
type request struct {
	Device device
	media
}

// Seq counts the player's commands. Events carry the last one applied, so the
// player can tell a report that predates its latest command.
type command struct {
	Action string
	Value  float64
	Seq    int
	media
}
type event struct {
	Devices  []device `json:"devices,omitempty"`
	State    string   `json:"state,omitempty"`
	Position *float64 `json:"position,omitempty"`
	Volume   *level   `json:"volume,omitempty"`
	Seq      int      `json:"seq,omitempty"`
	Notice   string   `json:"notice,omitempty"`
	Error    string   `json:"error,omitempty"`
}

// One service of the TV, such as AVTransport or RenderingControl.
type tv struct {
	client  *soap.SOAPClient
	service string
}

type limitedBody struct {
	io.Reader
	io.Closer
}

type boundedTransport struct{ http.RoundTripper }

func (t boundedTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	resp, err := t.RoundTripper.RoundTrip(r)
	if err == nil {
		resp.Body = limitedBody{io.LimitReader(resp.Body, 512<<10), resp.Body}
	}
	return resp, err
}

func newTV(d device, s service) (*tv, error) {
	u := endpoint(&url.URL{}, s.Control, d.Address)
	local, peer := net.ParseIP(d.Local), net.ParseIP(d.Address)
	known := validService(s.Type) || strings.HasPrefix(s.Type, rendering) || strings.HasPrefix(s.Type, connection)
	if u == nil || !known || !(private(local) && private(peer) || local.IsLoopback() && peer.IsLoopback()) {
		return nil, errors.New("设备地址不可用，请重新搜索。")
	}
	c := client(d.Local)
	c.Timeout = 0 // Set for each action in call.
	c.Transport = boundedTransport{c.Transport}
	return &tv{&soap.SOAPClient{EndpointURL: *u, HTTPClient: *c}, s.Type}, nil
}

var instance = struct{ InstanceID string }{"0"}

func (t *tv) call(ctx context.Context, action string, in, out any) error {
	if in == nil {
		in = &instance
	}
	// Loading or seeking may answer only once the TV has read part of the file.
	limit := 10 * time.Second
	if strings.HasPrefix(action, "Get") {
		limit = 3 * time.Second
	}
	ctx, cancel := context.WithTimeout(ctx, limit)
	defer cancel()
	return t.client.PerformActionCtx(ctx, t.service, action, in, out)
}

func (t *tv) play(ctx context.Context) error {
	return t.call(ctx, "Play", &struct{ InstanceID, Speed string }{"0", "1"}, nil)
}

func (t *tv) seek(ctx context.Context, seconds float64) error {
	target := clock(max(0, int(seconds)))
	err := t.call(ctx, "Seek", &struct{ InstanceID, Unit, Target string }{"0", "REL_TIME", target}, nil)
	var fault *soap.SOAPFaultError
	if errors.As(err, &fault) && fault.Detail.UPnPError.Errorcode == 710 {
		return t.call(ctx, "Seek", &struct{ InstanceID, Unit, Target string }{"0", "ABS_TIME", target}, nil)
	}
	return err
}

func (t *tv) load(ctx context.Context, s *stream, m media) error {
	args := struct{ InstanceID, CurrentURI, CurrentURIMetaData string }{"0", s.uri, s.metadata(m.Title, m.Duration)}
	var err error
	for range 3 {
		if err = t.call(ctx, "SetAVTransportURI", &args, nil); err == nil || ctx.Err() != nil {
			return err
		}
		var fault *soap.SOAPFaultError
		if !errors.As(err, &fault) {
			return err
		}
		if code := fault.Detail.UPnPError.Errorcode; code == 701 || code == 705 {
			// Some renderers only accept a replacement while STOPPED.
			t.call(ctx, "Stop", nil, nil)
			pause(ctx, 300*time.Millisecond)
		} else {
			// Older receivers sometimes reject DIDL-Lite even for playable files.
			args.CurrentURIMetaData = ""
		}
	}
	return err
}

func pause(ctx context.Context, d time.Duration) {
	select {
	case <-ctx.Done():
	case <-time.After(d):
	}
}

func parseTime(v string) *float64 {
	p := strings.Split(v, ":")
	if len(p) != 3 {
		return nil
	}
	h, e1 := strconv.Atoi(p[0])
	m, e2 := strconv.Atoi(p[1])
	s, e3 := strconv.ParseFloat(p[2], 64)
	if e1 != nil || e2 != nil || e3 != nil || h < 0 || h > 9999 || m < 0 || m > 59 || !(s >= 0 && s < 60) {
		return nil
	}
	value := float64(h*3600+m*60) + s
	return &value
}

type position struct{ TrackURI, RelTime, AbsTime string }

func (p position) foreign(own ...string) bool {
	path := strings.TrimSpace(p.TrackURI)
	return strings.HasPrefix(path, "http") && !slices.Contains(own, path)
}

func (t *tv) stop(own ...string) {
	ctx, cancel := context.WithTimeout(context.Background(), 1800*time.Millisecond)
	defer cancel()
	var p position
	if t.call(ctx, "GetPositionInfo", nil, &p) == nil && p.foreign(own...) {
		return
	}
	t.call(ctx, "Stop", nil, nil)
}

func main() {
	log.SetOutput(io.Discard)
	out := json.NewEncoder(os.Stdout)
	emit := func(e event) {
		if out.Encode(e) != nil {
			os.Exit(1)
		}
	}
	if len(os.Args) == 2 && os.Args[1] == "--discover" {
		if err := discover(func(list []device) { emit(event{Devices: list}) }); err != nil {
			emit(event{Error: err.Error()})
		}
		return
	}
	in := json.NewDecoder(os.Stdin)
	var r request
	if in.Decode(&r) != nil {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	commands := make(chan command, 8)
	go func() {
		defer cancel()
		for {
			var cmd command
			if in.Decode(&cmd) != nil {
				return
			}
			select {
			case commands <- cmd:
			case <-ctx.Done():
				return
			}
		}
	}()
	if err := cast(ctx, r, commands, emit); err != nil && ctx.Err() == nil {
		emit(event{Error: err.Error()})
	}
}
