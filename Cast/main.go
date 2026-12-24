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
	"strconv"
	"strings"
	"time"

	"github.com/huin/goupnp/soap"
)

type request struct {
	Device             device
	File, Title        string
	Position, Duration float64
}
type command struct {
	Action string
	Value  float64
}
type event struct {
	Devices  []device `json:"devices,omitempty"`
	State    string   `json:"state,omitempty"`
	Position *float64 `json:"position,omitempty"`
	Notice   string   `json:"notice,omitempty"`
	Error    string   `json:"error,omitempty"`
}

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

func newTV(d device) (*tv, error) {
	u := endpoint(&url.URL{}, d.Control, d.Address)
	local, peer := net.ParseIP(d.Local), net.ParseIP(d.Address)
	if u == nil || !validService(d.Service) || !(private(local) && private(peer) || local.IsLoopback() && peer.IsLoopback()) {
		return nil, errors.New("设备地址不可用，请重新搜索。")
	}
	c := client(d.Local)
	c.Transport = boundedTransport{c.Transport}
	return &tv{&soap.SOAPClient{EndpointURL: *u, HTTPClient: *c}, d.Service}, nil
}

var instance = struct{ InstanceID string }{"0"}

func (t *tv) call(ctx context.Context, action string, in, out any) error {
	if in == nil {
		in = &instance
	}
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

func (t *tv) load(ctx context.Context, s *stream, r request) error {
	args := struct{ InstanceID, CurrentURI, CurrentURIMetaData string }{"0", s.uri, s.metadata(r.Title, r.Duration)}
	err := t.call(ctx, "SetAVTransportURI", &args, nil)
	var fault *soap.SOAPFaultError
	if errors.As(err, &fault) {
		if fault.Detail.UPnPError.Errorcode == 701 {
			// Some renderers only accept a replacement while STOPPED.
			if t.call(ctx, "Stop", nil, nil) != nil {
				return err
			}
		} else {
			// Older receivers sometimes reject DIDL-Lite even for playable files.
			args.CurrentURIMetaData = ""
		}
		err = t.call(ctx, "SetAVTransportURI", &args, nil)
	}
	return err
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

func (p position) foreign(uri string) bool {
	path := strings.TrimSpace(p.TrackURI)
	return strings.HasPrefix(path, "http") && path != uri
}

func (t *tv) stop(uri string) {
	ctx, cancel := context.WithTimeout(context.Background(), 1800*time.Millisecond)
	defer cancel()
	var p position
	if t.call(ctx, "GetPositionInfo", nil, &p) == nil && p.foreign(uri) {
		return
	}
	t.call(ctx, "Stop", nil, nil)
}

func cast(ctx context.Context, r request, commands <-chan command, emit func(event)) error {
	t, err := newTV(r.Device)
	if err != nil {
		return err
	}
	s, err := openStream(r.Device.Local, r.Device.Address, r.File)
	if err != nil {
		return err
	}
	owned := false
	defer func() {
		s.close()
		if owned {
			t.stop(s.uri)
		}
	}()
	if t.load(ctx, s, r) != nil {
		return errors.New("电视无法载入影片，请确认已开启 DLNA 并支持该格式。")
	}
	owned = true
	if t.play(ctx) != nil {
		select {
		case <-ctx.Done():
			return nil
		case <-time.After(600 * time.Millisecond):
		}
		if t.play(ctx) != nil {
			return errors.New("电视未能开始播放，请检查影片编码或重试。")
		}
	}

	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	lastActive := time.Now()
	connected := false
	failures, stops := 0, 0
	last := r.Position
	for {
		select {
		case <-ctx.Done():
			return nil
		case cmd := <-commands:
			var err error
			switch cmd.Action {
			case "play":
				err = t.play(ctx)
			case "pause":
				err = t.call(ctx, "Pause", nil, nil)
			case "seek":
				err = t.seek(ctx, cmd.Value)
			default:
				continue
			}
			if err != nil {
				emit(event{Notice: "电视未执行操作，请稍后重试或使用遥控器。"})
			}
		case <-tick.C:
		}
		var info struct{ CurrentTransportState string }
		err := t.call(ctx, "GetTransportInfo", nil, &info)
		if ctx.Err() != nil {
			return nil
		}
		if !connected && time.Since(lastActive) > 18*time.Second {
			return errors.New("电视没有开始读取影片，请检查防火墙、网络和电视支持的格式。")
		}
		if err != nil {
			failures++
			if failures >= 4 {
				return errors.New("与电视的连接已中断，可从上次进度继续。")
			}
			continue
		}
		failures = 0
		state := strings.TrimSpace(info.CurrentTransportState)
		switch state {
		case "STOPPED", "NO_MEDIA_PRESENT":
			if !connected {
				continue
			}
			stops++
			if stops < 2 {
				continue
			}
			owned = false
			if r.Duration > 0 && last >= r.Duration-2 {
				emit(event{State: "ended"})
			} else {
				emit(event{State: "stopped"})
			}
			return nil
		case "PLAYING", "PAUSED_PLAYBACK", "PAUSED":
			stops = 0
		default:
			if connected && time.Since(lastActive) > 45*time.Second {
				return errors.New("电视长时间未恢复播放，请检查网络后重新投屏。")
			}
			continue
		}
		if !s.requested.Load() {
			continue
		}
		lastActive = time.Now()
		update := event{State: "playing"}
		if state != "PLAYING" {
			update.State = "paused"
		}
		var p position
		if t.call(ctx, "GetPositionInfo", nil, &p) == nil && p.foreign(s.uri) {
			owned = false
			emit(event{State: "stopped"})
			return nil
		}
		if !connected && r.Position >= 1 && t.seek(ctx, r.Position) == nil {
			update.Position = &r.Position
		} else {
			if !connected && r.Position >= 1 {
				update.Notice = "电视暂不支持跳转，将从头播放。"
			}
			update.Position = parseTime(p.RelTime)
			if update.Position == nil {
				update.Position = parseTime(p.AbsTime)
			}
		}
		if update.Position != nil {
			last = *update.Position
		}
		connected = true
		emit(update)
	}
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
		list, err := discover()
		if err != nil {
			emit(event{Error: err.Error()})
		} else {
			emit(event{Devices: list})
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
