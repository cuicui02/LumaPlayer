package main

import (
	"context"
	"encoding/xml"
	"io"
	"math"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// Volume in the TV's own steps, from 0 to Max.
type level struct {
	Value int  `json:"value"`
	Max   int  `json:"max"`
	Muted bool `json:"muted"`
}

type mixer struct {
	tv    *tv
	level level
	next  time.Time
	fails int
}

func newMixer(d device) *mixer {
	if d.Volume == nil {
		return nil
	}
	t, err := newTV(d, *d.Volume)
	if err != nil {
		return nil
	}
	return &mixer{tv: t}
}

type channel struct{ InstanceID, Channel string }

// The remote can change the volume too, so this runs every few seconds.
// Returns nil when nothing changed.
func (m *mixer) poll(ctx context.Context, d device) *level {
	if m == nil || m.fails > 2 || time.Now().Before(m.next) {
		return nil
	}
	m.next = time.Now().Add(3 * time.Second)
	now := m.level
	if now.Max == 0 {
		now.Max = volumeMax(ctx, d)
	}
	var volume struct{ CurrentVolume string }
	var mute struct{ CurrentMute string }
	in := &channel{"0", "Master"}
	err := m.tv.call(ctx, "GetVolume", in, &volume)
	value, bad := strconv.Atoi(strings.TrimSpace(volume.CurrentVolume))
	if err != nil || bad != nil || value < 0 {
		m.fails++
		return nil
	}
	m.fails = 0
	now.Value = min(value, now.Max)
	if m.tv.call(ctx, "GetMute", in, &mute) == nil {
		v := strings.ToLower(strings.TrimSpace(mute.CurrentMute))
		now.Muted = v == "1" || v == "true"
	}
	if now == m.level {
		return nil
	}
	m.level = now
	return &now
}

func (m *mixer) set(ctx context.Context, value float64) error {
	target := int(math.Round(min(float64(m.level.Max), max(0, value))))
	err := m.tv.call(ctx, "SetVolume", &struct{ InstanceID, Channel, DesiredVolume string }{"0", "Master", strconv.Itoa(target)}, nil)
	if err == nil {
		m.level.Value = target
	}
	return err
}

func (m *mixer) mute(ctx context.Context, muted bool) error {
	desired := "0"
	if muted {
		desired = "1"
	}
	err := m.tv.call(ctx, "SetMute", &struct{ InstanceID, Channel, DesiredMute string }{"0", "Master", desired}, nil)
	if err == nil {
		m.level.Muted = muted
	}
	return err
}

// Most TVs count to 100, some to 30 or 50. The service description tells.
func volumeMax(ctx context.Context, d device) int {
	const usual = 100
	u := endpoint(&url.URL{}, d.Volume.Info, d.Address)
	if u == nil {
		return usual
	}
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return usual
	}
	c := client(d.Local)
	defer c.CloseIdleConnections()
	resp, err := c.Do(req)
	if err != nil {
		return usual
	}
	defer resp.Body.Close()
	var info struct {
		Variables []struct {
			Name string `xml:"name"`
			Max  string `xml:"allowedValueRange>maximum"`
		} `xml:"serviceStateTable>stateVariable"`
	}
	if resp.StatusCode != http.StatusOK || xml.NewDecoder(io.LimitReader(resp.Body, 512<<10)).Decode(&info) != nil {
		return usual
	}
	for _, v := range info.Variables {
		if n, err := strconv.Atoi(strings.TrimSpace(v.Max)); strings.TrimSpace(v.Name) == "Volume" && err == nil && n > 0 {
			return n
		}
	}
	return usual
}
