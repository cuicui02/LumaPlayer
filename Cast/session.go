package main

import (
	"context"
	"errors"
	"math"
	"slices"
	"strings"
	"time"
)

// One session covers every episode sent to the TV. Changing files inside it
// avoids a late Stop for the old file cutting off the new one.
type session struct {
	ctx    context.Context
	device device
	tv     *tv
	mixer  *mixer
	sink   []string
	emit   func(event)

	media media
	s     *stream // nil after the end of a file, while the next one may follow
	old   string  // address of the previous file, which the TV may still report
	owned bool
	seq   int

	started, active, lost time.Time
	connected, retried    bool
	resumes, stops        int

	last    float64
	lastAt  time.Time
	cleared time.Time // when the clock fell back to zero without a seek
	playing bool

	// TVs keep reporting the old state for a moment after they accept a command.
	want      string
	wantUntil time.Time
	jump      jump
}

type jump struct {
	from, to float64
	until    time.Time
	retry    bool
}

var errFormat = errors.New("电视读取了影片但没有播放，可能不支持它的封装、编码或音轨。")

func cast(ctx context.Context, r request, commands <-chan command, emit func(event)) error {
	t, err := newTV(r.Device, service{Type: r.Device.Service, Control: r.Device.Control})
	if err != nil {
		return err
	}
	c := &session{ctx: ctx, device: r.Device, tv: t, mixer: newMixer(r.Device), emit: emit}
	c.sink = c.formats()
	defer c.finish()
	if err := c.open(r.media); err != nil {
		return err
	}
	timer := time.NewTimer(0)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return nil
		case cmd := <-commands:
			for _, cmd := range latest(cmd, commands) {
				if err := c.run(cmd); err != nil {
					return err
				}
			}
		case <-timer.C:
		}
		if over, err := c.poll(); over || err != nil {
			return err
		}
		if level := c.volume(); level != nil {
			c.report(event{Volume: level})
		}
		pace := time.Second
		if !c.connected {
			pace = 350 * time.Millisecond
		}
		timer.Reset(pace)
	}
}

func (c *session) report(e event) {
	e.Seq = c.seq
	c.emit(e)
}

func (c *session) formats() []string {
	if c.device.Formats == nil {
		return nil
	}
	t, err := newTV(c.device, *c.device.Formats)
	if err != nil {
		return nil
	}
	ctx, cancel := context.WithTimeout(c.ctx, 1500*time.Millisecond)
	defer cancel()
	var info struct{ Sink string }
	t.call(ctx, "GetProtocolInfo", &struct{}{}, &info)
	return parseSink(info.Sink)
}

func (c *session) open(m media) error {
	s, err := openStream(c.ctx, c.device.Local, c.device.Address, m, c.sink)
	if err != nil {
		return err
	}
	if previous := c.s; previous != nil {
		c.old = previous.uri
		defer previous.close()
	}
	now := time.Now()
	c.s, c.media = s, m
	c.started, c.active, c.lost = now, now, time.Time{}
	c.connected, c.retried, c.resumes, c.stops = false, false, 0, 0
	c.last, c.lastAt, c.cleared, c.playing = m.Position, now, time.Time{}, false
	c.want, c.jump = "", jump{}
	return c.begin()
}

func (c *session) begin() error {
	if c.tv.load(c.ctx, c.s, c.media) != nil {
		if !c.s.listed {
			return errors.New("电视无法载入影片，它没有声明支持这种文件格式。")
		}
		return errors.New("电视无法载入影片，请确认已开启 DLNA 并支持该格式。")
	}
	c.owned = true
	if c.tv.play(c.ctx) != nil {
		pause(c.ctx, 600*time.Millisecond)
		if c.tv.play(c.ctx) != nil {
			return errors.New("电视未能开始播放，请检查影片编码或重试。")
		}
	}
	return nil
}

func (c *session) finish() {
	if c.s == nil {
		return
	}
	c.s.close()
	if c.owned {
		c.tv.stop(c.s.uri, c.old)
	}
}

func (c command) kind() string {
	if c.Action == "pause" {
		return "play"
	}
	return c.Action
}

// Drops commands that a later one has replaced, such as the middle of a drag.
func latest(first command, queue <-chan command) []command {
	list := []command{first}
	for {
		select {
		case cmd := <-queue:
			list = append(list, cmd)
			continue
		default:
		}
		var keep []command
		for i, cmd := range list {
			sound := cmd.Action == "volume" || cmd.Action == "mute"
			if !slices.ContainsFunc(list[i+1:], func(next command) bool {
				return next.kind() == cmd.kind() || next.Action == "load" && !sound
			}) {
				keep = append(keep, cmd)
			}
		}
		return keep
	}
}

func (c *session) run(cmd command) error {
	c.seq = cmd.Seq
	if cmd.Action == "load" {
		return c.open(cmd.media)
	}
	if c.s == nil {
		return nil
	}
	var err error
	now := time.Now()
	switch cmd.Action {
	case "play":
		if err = c.tv.play(c.ctx); err == nil {
			c.want, c.wantUntil = "playing", time.Now().Add(3*time.Second)
		}
	case "pause":
		if err = c.tv.call(c.ctx, "Pause", nil, nil); err == nil {
			c.want, c.wantUntil = "paused", time.Now().Add(3*time.Second)
		}
	case "seek":
		if err = c.tv.seek(c.ctx, cmd.Value); err == nil {
			c.jumped(c.at(now), cmd.Value, false)
		}
	case "volume", "mute":
		if c.mixer == nil || c.mixer.level.Max == 0 {
			return nil
		}
		if cmd.Action == "volume" {
			err = c.mixer.set(c.ctx, cmd.Value)
		} else {
			err = c.mixer.mute(c.ctx, cmd.Value != 0)
		}
		// Confirms the change, or restores the real level after a failure.
		level := c.mixer.level
		c.report(event{Volume: &level})
		c.mixer.next = time.Now().Add(2 * time.Second)
	}
	if err != nil && c.ctx.Err() == nil {
		c.report(event{Notice: "电视未执行操作，请稍后重试或使用遥控器。"})
	}
	return nil
}

func (c *session) volume() *level {
	if !c.connected || c.s == nil {
		return nil
	}
	return c.mixer.poll(c.ctx, c.device)
}

func (c *session) jumped(from, to float64, retry bool) {
	now := time.Now()
	c.jump = jump{from, to, now.Add(5 * time.Second), retry}
	c.last, c.lastAt = to, now
}

// Where playback should be by now, going by the last report.
func (c *session) at(now time.Time) float64 {
	if !c.playing {
		return c.last
	}
	return c.last + min(5, now.Sub(c.lastAt).Seconds())
}

// The last report can be a few seconds short of the end.
func (c *session) finished(now time.Time) bool {
	d := c.media.Duration
	return d > 0 && c.at(now) >= d-min(6, max(2, d/20))
}

func stopped(state string) bool { return state == "STOPPED" || state == "NO_MEDIA_PRESENT" }

// Reports whether the session is over.
func (c *session) poll() (bool, error) {
	now := time.Now()
	if c.s == nil {
		return now.Sub(c.active) > time.Minute, nil
	}
	var info struct{ CurrentTransportState string }
	err := c.tv.call(c.ctx, "GetTransportInfo", nil, &info)
	if c.ctx.Err() != nil {
		return true, nil
	}
	now = time.Now()
	state := strings.TrimSpace(info.CurrentTransportState)
	if !c.connected {
		if err := c.waiting(state, now); err != nil {
			return true, err
		}
	}
	if err != nil {
		if c.lost.IsZero() {
			c.lost = now
		}
		// A TV that still reads the file is playing it, even if its controls hang.
		seen := c.lost
		if read := c.s.lastRead(); read.After(seen) {
			seen = read
		}
		if now.Sub(seen) > 12*time.Second {
			return true, errors.New("与电视的连接已中断，可从上次进度继续。")
		}
		if c.connected && now.Sub(c.lost) > 2*time.Second {
			c.report(event{State: "reconnecting"})
		}
		return false, nil
	}
	c.lost = time.Time{}
	switch {
	case stopped(state):
		if !c.connected {
			return false, nil
		}
		if !c.finished(now) {
			if now.Before(c.jump.until) {
				return false, nil
			}
			c.stops++
			if c.stops < 2 {
				return false, nil
			}
			c.owned = false
			c.report(event{State: "stopped"})
			return true, nil
		}
		c.owned = false
		c.old = c.s.uri
		c.s.close()
		c.s, c.active = nil, now
		c.report(event{State: "ended"})
		return false, nil
	case state == "PLAYING", state == "PAUSED_PLAYBACK", state == "PAUSED":
		c.stops = 0
	default:
		if c.connected {
			quiet := now.Sub(c.active)
			if quiet > 45*time.Second {
				return true, errors.New("电视长时间未恢复播放，请检查网络后重新投屏。")
			}
			if quiet > 2500*time.Millisecond {
				c.report(event{State: "buffering"})
			}
		}
		return false, nil
	}
	if !c.s.requested.Load() {
		return false, nil
	}
	c.active = now
	return c.progress(state == "PLAYING", now), nil
}

// Watches a file the TV has not started yet.
func (c *session) waiting(state string, now time.Time) error {
	waited, requested := now.Sub(c.started), c.s.requested.Load()
	idle := stopped(state) && now.Sub(c.s.lastRead()) > 4*time.Second
	switch {
	case waited > 8*time.Second && !c.retried && idle:
		// The first request sometimes only wakes the TV's player. Leave a TV
		// that says it is loading alone.
		c.retried = true
		c.tv.call(c.ctx, "Stop", nil, nil)
		return c.begin()
	case waited > 16*time.Second && requested && idle:
		return errFormat
	case waited > 22*time.Second && !requested:
		return errors.New("电视没有开始读取影片，请检查防火墙和网络。")
	case waited > 45*time.Second:
		return errFormat
	}
	return nil
}

// Handles a TV that is playing or paused. Reports whether the session is over.
func (c *session) progress(playing bool, now time.Time) bool {
	var p position
	known := c.tv.call(c.ctx, "GetPositionInfo", nil, &p) == nil
	if known && p.foreign(c.s.uri, c.old) {
		c.owned = false
		c.report(event{State: "stopped"})
		return true
	}
	if !c.connected && c.old != "" && strings.TrimSpace(p.TrackURI) == c.old && now.Sub(c.started) < 3*time.Second {
		return false
	}
	at := parseTime(p.RelTime)
	if at == nil {
		at = parseTime(p.AbsTime)
	}
	// Some TVs clear the clock a moment before they say STOPPED. Taking that
	// zero would lose the viewer's place and hide that the film ended. After a
	// real return to the start, the clock soon moves on.
	if c.connected && at != nil && *at < 1 && c.last >= 5 && c.jump.until.IsZero() {
		if c.cleared.IsZero() {
			c.cleared = now
		}
		if c.finished(now) || now.Sub(c.cleared) < 5*time.Second {
			return false
		}
	}
	c.cleared = time.Time{}
	update := event{State: "paused"}
	if playing {
		update.State = "playing"
	}
	if !c.connected {
		if target := c.media.Position; target >= 1 {
			from := 0.0
			if at != nil {
				from = *at
			}
			if c.tv.seek(c.ctx, target) == nil {
				c.jumped(from, target, true)
			} else if c.resumes++; c.resumes < 5 {
				// Many TVs refuse to seek until the first pictures are decoded.
				return false
			} else {
				update.Notice = "电视暂不支持跳转，将从头播放。"
			}
		}
		if c.s.plain && update.Notice == "" {
			update.Notice = "未能转换这部影片的内封字幕，电视可能不显示字幕。"
		}
		c.connected = true
	}
	if c.want == update.State || now.After(c.wantUntil) {
		c.want = ""
	} else if c.want != "" {
		update.State = c.want
	}
	if at != nil {
		value, notice := c.settle(*at, playing, now)
		at = &value
		if notice != "" {
			update.Notice = notice
		}
		c.last, c.lastAt = value, now
	} else if !c.jump.until.IsZero() {
		at = &c.jump.to
		c.jump = jump{}
	}
	c.playing = playing
	update.Position = at
	c.report(update)
	return false
}

// Holds the target of a seek until the TV's own clock has caught up with it.
func (c *session) settle(at float64, playing bool, now time.Time) (float64, string) {
	j := c.jump
	if j.until.IsZero() || math.Abs(at-j.to) <= math.Abs(at-j.from) {
		c.jump = jump{}
		return at, ""
	}
	if !playing {
		// Some clocks stand still until playback resumes.
		c.jump.until = now.Add(5 * time.Second)
		return j.to, ""
	}
	if now.Before(j.until) {
		return j.to, ""
	}
	if j.retry && c.tv.seek(c.ctx, j.to) == nil {
		c.jumped(at, j.to, false)
		return j.to, ""
	}
	c.jump = jump{}
	return at, "电视没有响应跳转，已按电视的实际进度显示。"
}
