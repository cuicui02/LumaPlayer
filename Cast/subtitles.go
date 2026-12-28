package main

import (
	"bytes"
	"cmp"
	"compress/zlib"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"math"
	"math/bits"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Many TVs list the picture (PGS) and styled (ASS) subtitles of an MKV file but
// draw neither. They do draw plain text. This presents such a file with text in
// the place of every one of those subtitles. Text is far smaller than what it
// replaces and a Void element covers the rest, so the length of the file, its
// index and every byte of picture and sound stay the same.
//
// Pictures are read when the TV gets near them, so playback starts at once.
type textFile struct {
	file    io.ReaderAt
	size    int64
	patches []*patch // sorted by offset, never overlapping
	tracks  []*textTrack
	wake    chan int64
	done    chan struct{}
	once    sync.Once
}

type patch struct {
	offset, size int64
	once         sync.Once
	make         func() []byte
	data         []byte
}

func (p *patch) bytes() []byte {
	p.once.Do(func() {
		if p.make != nil {
			p.data = p.make()
			p.make = nil
		}
	})
	return p.data
}

type textTrack struct {
	number    uint64
	uid       uint64
	frames    int // as counted by the program that wrote the file, or 0
	pictures  bool
	zlib      bool
	languages string
	cues      []*subtitle
	reading   sync.Mutex
}

type subtitle struct {
	offset, size int64 // the whole element
	time         int64
	cluster      int64
	once         sync.Once
	sign         string
}

const (
	idEBML       = 0x1A45DFA3
	idSegment    = 0x18538067
	idSeekHead   = 0x114D9B74
	idSeek       = 0x4DBB
	idSeekID     = 0x53AB
	idSeekPos    = 0x53AC
	idInfo       = 0x1549A966
	idScale      = 0x2AD7B1
	idTracks     = 0x1654AE6B
	idTrack      = 0xAE
	idNumber     = 0xD7
	idUID        = 0x73C5
	idCodec      = 0x86
	idPrivate    = 0x63A2
	idEncodings  = 0x6D80
	idEncoding   = 0x6240
	idEncryption = 0x5035
	idComp       = 0x5034
	idAlgo       = 0x4254
	idLanguage   = 0x22B59C
	idLanguageB  = 0x22B59D
	idName       = 0x536E
	idLacing     = 0x9C
	idCluster    = 0x1F43B675
	idTimestamp  = 0xE7
	idSimple     = 0xA3
	idGroup      = 0xA0
	idBlock      = 0xA1
	idDuration   = 0x9B
	idCues       = 0x1C53BB6B
	idCuePoint   = 0xBB
	idCueTime    = 0xB3
	idCuePlace   = 0xB7
	idCueTrack   = 0xF7
	idCueCluster = 0xF1
	idCueOffset  = 0xF0
	idTags       = 0x1254C367
	idTag        = 0x7373
	idTargets    = 0x63C0
	idTagUID     = 0x63C5
	idSimpleTag  = 0x67C8
	idTagName    = 0x45A3
	idTagString  = 0x4487
	idCRC        = 0xBF
	idVoid       = 0xEC
)

var errMKV = errors.New("unsupported Matroska file")

type element struct {
	id         uint32
	start      int64 // of the element
	body, size int64
}

func (e element) end() int64 { return e.body + e.size }

func parseHeader(b []byte, at int64) (element, error) {
	if len(b) < 2 || b[0] == 0 {
		return element{}, errMKV
	}
	n := bits.LeadingZeros8(b[0]) + 1
	if n > 4 || len(b) <= n || b[n] == 0 {
		return element{}, errMKV
	}
	var id uint32
	for _, c := range b[:n] {
		id = id<<8 | uint32(c)
	}
	size, m, ok := parseVint(b[n:])
	if !ok {
		return element{}, errMKV
	}
	return element{id, at, at + int64(n+m), int64(size)}, nil
}

// Rejects the reserved value for an unknown size.
func parseVint(b []byte) (value uint64, n int, ok bool) {
	if len(b) == 0 || b[0] == 0 {
		return 0, 0, false
	}
	n = bits.LeadingZeros8(b[0]) + 1
	if len(b) < n {
		return 0, 0, false
	}
	value = uint64(b[0]) & (1<<(8-n) - 1)
	for _, c := range b[1:n] {
		value = value<<8 | uint64(c)
	}
	return value, n, value != 1<<(7*n)-1
}

func (f *textFile) header(at int64) (element, error) {
	var b [12]byte
	n, _ := f.file.ReadAt(b[:], at)
	e, err := parseHeader(b[:n], at)
	if err == nil && e.end() > f.size {
		err = errMKV
	}
	return e, err
}

// Loads a small element whole.
func (f *textFile) load(e element) ([]byte, error) {
	if e.size > 32<<20 {
		return nil, errMKV
	}
	b := make([]byte, e.size)
	_, err := f.file.ReadAt(b, e.body)
	return b, err
}

// Walks the children of a loaded element. Offsets count from its first byte.
func children(b []byte, visit func(e element, body []byte)) error {
	for at := int64(0); at < int64(len(b)); {
		e, err := parseHeader(b[at:], at)
		if err != nil || e.end() > int64(len(b)) {
			return errMKV
		}
		visit(e, b[e.body:e.end()])
		at = e.end()
	}
	return nil
}

func number(b []byte) (v uint64) {
	for _, c := range b {
		v = v<<8 | uint64(c)
	}
	return v
}

func appendElement(out []byte, id uint32, body []byte) []byte {
	for shift := 24; shift >= 0; shift -= 8 {
		if id>>shift != 0 {
			out = append(out, byte(id>>shift))
		}
	}
	n := 1
	for uint64(len(body)) >= 1<<(7*n)-1 {
		n++
	}
	out = appendSize(out, uint64(len(body)), n)
	return append(out, body...)
}

func appendSize(out []byte, size uint64, n int) []byte {
	size |= 1 << (7 * n)
	for i := n - 1; i >= 0; i-- {
		out = append(out, byte(size>>(8*i)))
	}
	return out
}

// The header of a Void element that fills exactly total bytes.
func void(total int64) []byte {
	if total < 2 {
		return nil
	}
	n := 1
	for n < 8 && uint64(total-1-int64(n)) >= 1<<(7*n)-1 {
		n++
	}
	return appendSize([]byte{idVoid}, uint64(total-1-int64(n)), n)
}

// Pads an element to the size of the one it replaces. Nothing fits a gap of a
// single byte, so then the length field of the element itself grows by one.
func fit(id uint32, body []byte, total int64) []byte {
	out := appendElement(nil, id, body)
	switch gap := total - int64(len(out)); {
	case gap < 0:
		return nil
	case gap == 1:
		idLen := (bits.Len32(id) + 7) / 8
		lengthLen := len(out) - idLen - len(body)
		out = append(appendSize(append([]byte(nil), out[:idLen]...), uint64(len(body)), lengthLen+1), body...)
	case gap > 1:
		out = append(out, void(gap)...)
	}
	return out
}

// Returns nil without an error when the file needs no change.
func openText(ctx context.Context, file io.ReaderAt, size int64, position float64) (*textFile, error) {
	f := &textFile{file: file, size: size, wake: make(chan int64, 1), done: make(chan struct{})}
	head, err := f.header(0)
	if err != nil || head.id != idEBML {
		return nil, errMKV
	}
	segment, err := f.header(head.end())
	if err != nil || segment.id != idSegment {
		return nil, errMKV
	}
	places := map[uint32]element{}
	note := func(e element) {
		if _, ok := places[e.id]; !ok {
			places[e.id] = e
		}
	}
	for at := segment.body; at < segment.end(); {
		e, err := f.header(at)
		if err != nil {
			return nil, err
		}
		note(e)
		if e.id == idCluster {
			break
		}
		if e.id == idSeekHead {
			b, err := f.load(e)
			if err != nil {
				return nil, err
			}
			children(b, func(_ element, b []byte) {
				var id, offset uint64
				children(b, func(e element, b []byte) {
					switch e.id {
					case idSeekID:
						id = number(b)
					case idSeekPos:
						offset = number(b)
					}
				})
				if e, err := f.header(segment.body + int64(offset)); err == nil && uint64(e.id) == id {
					note(e)
				}
			})
		}
		at = e.end()
	}
	scale := uint64(1e6) // nanoseconds in a unit of time
	if b, err := f.load(places[idInfo]); err == nil {
		children(b, func(e element, b []byte) {
			if v := number(b); e.id == idScale && v > 0 && v <= 1e9 {
				scale = number(b)
			}
		})
	}
	tracks, ok := places[idTracks]
	if !ok {
		return nil, errMKV
	}
	if err := f.rewriteTracks(tracks); err != nil || len(f.tracks) == 0 {
		return nil, err
	}
	if tags, ok := places[idTags]; ok {
		f.countFrames(tags)
	}
	cues, ok := places[idCues]
	if !ok || !f.readCues(cues, segment) {
		if err := f.scan(ctx, places[idCluster], segment); err != nil {
			return nil, err
		}
	}
	f.replaceSubtitles(scale)
	go f.readAhead()
	f.ahead(f.offsetAt(int64(position * 1e9 / float64(scale))))
	return f, nil
}

// Changes the description of each subtitle track to plain text.
func (f *textFile) rewriteTracks(tracks element) error {
	b, err := f.load(tracks)
	if err != nil {
		return err
	}
	return children(b, func(e element, b []byte) {
		at := tracks.body + e.start
		if e.id == idCRC {
			f.patches = append(f.patches, &patch{offset: at, size: e.end() - e.start, data: void(e.end() - e.start)})
		}
		if e.id != idTrack {
			return
		}
		t := &textTrack{}
		codec, language, name := "", "", ""
		plain := true
		children(b, func(e element, b []byte) {
			switch e.id {
			case idNumber:
				t.number = number(b)
			case idUID:
				t.uid = number(b)
			case idCodec:
				codec = strings.TrimRight(string(b), "\x00")
			case idLanguage:
				if language == "" {
					language = string(b)
				}
			case idLanguageB:
				language = string(b)
			case idName:
				name = string(b)
			case idEncodings:
				// Without a method the default is zlib. Encryption and rarer
				// methods leave the track as it is.
				count := 0
				children(b, func(_ element, b []byte) {
					count++
					children(b, func(e element, b []byte) {
						switch e.id {
						case idEncryption:
							plain = false
						case idComp:
							t.zlib = true
							children(b, func(e element, b []byte) {
								if e.id == idAlgo && number(b) != 0 {
									plain = false
								}
							})
						}
					})
				})
				plain = plain && count < 2
			}
		})
		t.pictures = codec == "S_HDMV/PGS"
		if !plain || t.number == 0 || !t.pictures && codec != "S_TEXT/ASS" && codec != "S_TEXT/SSA" {
			return
		}
		t.languages = recognitionLanguages(language, name)
		drop := []uint32{idPrivate, idEncodings}
		var out []byte
		for _, extra := range []uint32{0, idLacing, idName} { // Dropped only for want of room.
			drop = append(drop, extra)
			var body []byte
			children(b, func(e element, value []byte) {
				if e.id == idCodec {
					body = appendElement(body, idCodec, []byte("S_TEXT/UTF8"))
				} else if !slices.Contains(drop, e.id) {
					body = append(body, b[e.start:e.end()]...)
				}
			})
			if out = fit(idTrack, body, e.end()-e.start); out != nil {
				break
			}
		}
		if out != nil {
			f.tracks = append(f.tracks, t)
			f.patches = append(f.patches, &patch{offset: at, size: e.end() - e.start, data: out})
		}
	})
}

func recognitionLanguages(language, name string) string {
	code, _, _ := strings.Cut(strings.ToLower(language), "-")
	traditional := strings.Contains(strings.ToLower(language), "hant") || strings.Contains(strings.ToLower(language), "tw") ||
		strings.Contains(strings.ToLower(language), "hk") || strings.Contains(name, "繁")
	switch code {
	case "chi", "zho", "zh", "yue":
		if traditional {
			return "zh-Hant,en-US"
		}
		return "zh-Hans,en-US"
	case "jpn", "ja":
		return "ja-JP,en-US"
	case "kor", "ko":
		return "ko-KR,en-US"
	case "fre", "fra", "fr":
		return "fr-FR,en-US"
	case "ger", "deu", "de":
		return "de-DE,en-US"
	case "spa", "es":
		return "es-ES,en-US"
	case "ita", "it":
		return "it-IT,en-US"
	case "por", "pt":
		return "pt-BR,en-US"
	case "rus", "ru":
		return "ru-RU,en-US"
	case "eng", "en":
		return "en-US"
	}
	return "zh-Hans,en-US"
}

func (f *textFile) countFrames(tags element) {
	b, err := f.load(tags)
	if err != nil {
		return
	}
	children(b, func(_ element, b []byte) {
		var uid uint64
		frames := 0
		children(b, func(e element, b []byte) {
			name, value := "", ""
			children(b, func(e element, b []byte) {
				switch e.id {
				case idTagUID:
					uid = number(b)
				case idTagName:
					name = string(b)
				case idTagString:
					value = string(b)
				}
			})
			if e.id == idSimpleTag && name == "NUMBER_OF_FRAMES" {
				frames, _ = strconv.Atoi(value)
			}
		})
		for _, t := range f.tracks {
			if t.uid == uid && uid != 0 {
				t.frames = frames
			}
		}
	})
}

func (f *textFile) track(number uint64) *textTrack {
	for _, t := range f.tracks {
		if t.number == number {
			return t
		}
	}
	return nil
}

// Most files list where each subtitle is. Reports whether the list is complete.
func (f *textFile) readCues(cues, segment element) bool {
	b, err := f.load(cues)
	if err != nil {
		return false
	}
	good := true
	clusters := map[int64]element{}
	children(b, func(_ element, b []byte) {
		var at uint64
		children(b, func(e element, b []byte) {
			if e.id == idCueTime {
				at = number(b)
			}
			if e.id != idCuePlace {
				return
			}
			var track, cluster, offset uint64
			known := false
			children(b, func(e element, b []byte) {
				switch e.id {
				case idCueTrack:
					track = number(b)
				case idCueCluster:
					cluster = number(b)
				case idCueOffset:
					offset, known = number(b), true
				}
			})
			t := f.track(track)
			if t == nil {
				return
			}
			start := segment.body + int64(cluster)
			c, ok := clusters[start]
			if !ok {
				c, err = f.header(start)
				if err != nil || c.id != idCluster {
					good = false
					return
				}
				clusters[start] = c
			}
			e, err := f.header(c.body + int64(offset))
			if !known || err != nil || e.id != idSimple && e.id != idGroup || e.end() > c.end() {
				good = false
				return
			}
			t.cues = append(t.cues, &subtitle{offset: e.start, size: e.end() - e.start, time: int64(at), cluster: c.body})
		})
	})
	for _, t := range f.tracks {
		// Without a count to compare with, a missing entry would go unnoticed.
		good = good && t.frames > 0 && len(t.cues) >= t.frames
	}
	if !good {
		for _, t := range f.tracks {
			t.cues = nil
		}
	}
	return good
}

// Finds the subtitles by stepping over every block. Reads headers only.
func (f *textFile) scan(ctx context.Context, first, segment element) error {
	if first.id != idCluster {
		return errMKV
	}
	ctx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	window := make([]byte, 64<<10)
	base, have := int64(-1), 0
	header := func(at int64) ([]byte, error) {
		if base < 0 || at < base || at+24 > base+int64(have) && base+int64(have) < f.size {
			n, err := f.file.ReadAt(window, at)
			if n == 0 {
				return nil, err
			}
			base, have = at, n
		}
		return window[at-base : have], nil
	}
	for at := first.start; at < segment.end(); {
		b, err := header(at)
		if err != nil {
			return err
		}
		c, err := parseHeader(b, at)
		if err != nil {
			return err
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		at = c.end()
		if c.id != idCluster {
			continue
		}
		var clock uint64
		for in := c.body; in < c.end(); {
			b, err := header(in)
			if err != nil {
				return err
			}
			e, err := parseHeader(b, in)
			if err != nil {
				return errMKV
			}
			in = e.end()
			inner := b[e.body-e.start:]
			switch e.id {
			case idTimestamp:
				if int64(len(inner)) >= e.size {
					clock = number(inner[:e.size])
				}
				continue
			case idGroup:
				g, err := parseHeader(inner, 0)
				if err != nil || g.id != idBlock {
					continue
				}
				inner = inner[g.body:]
			case idSimple:
			default:
				continue
			}
			track, n, ok := parseVint(inner)
			if t := f.track(track); ok && t != nil && len(inner) >= n+2 {
				t.cues = append(t.cues, &subtitle{offset: e.start, size: e.end() - e.start,
					time: int64(clock) + int64(int16(binary.BigEndian.Uint16(inner[n:]))), cluster: c.body})
			}
		}
	}
	return nil
}

func (f *textFile) replaceSubtitles(scale uint64) {
	clusters := map[int64]bool{}
	for _, t := range f.tracks {
		slices.SortStableFunc(t.cues, func(a, b *subtitle) int { return cmp.Compare(a.time, b.time) })
		t.cues = slices.CompactFunc(t.cues, func(a, b *subtitle) bool { return a.offset == b.offset })
		for i, c := range t.cues {
			f.patches = append(f.patches, &patch{offset: c.offset, size: c.size, make: func() []byte { return f.text(t, i, int64(scale)) }})
			clusters[c.cluster] = true
		}
	}
	// A changed cluster no longer matches its checksum.
	for at := range clusters {
		if e, err := f.header(at); err == nil && e.id == idCRC {
			f.patches = append(f.patches, &patch{offset: at, size: e.end() - at, data: void(e.end() - at)})
		}
	}
	slices.SortFunc(f.patches, func(a, b *patch) int { return cmp.Compare(a.offset, b.offset) })
}

// Splits a subtitle block into its head (track, time and flags) and contents.
func (f *textFile) block(t *textTrack, c *subtitle) (head, data []byte, length int64, err error) {
	raw := make([]byte, c.size)
	if _, err = f.file.ReadAt(raw, c.offset); err != nil {
		return
	}
	outer, err := parseHeader(raw, 0)
	if err != nil {
		return
	}
	b := raw[outer.body:]
	if outer.id == idGroup {
		group := b
		b = nil
		children(group, func(e element, value []byte) {
			switch e.id {
			case idBlock:
				b = value
			case idDuration:
				length = int64(number(value))
			}
		})
	}
	_, n, ok := parseVint(b)
	if !ok || len(b) < n+3 || b[n+2]&0x06 != 0 {
		return nil, nil, 0, errMKV
	}
	head, data = append([]byte(nil), b[:n+3]...), b[n+3:]
	head[n+2] = 0
	if t.zlib {
		r, zerr := zlib.NewReader(bytes.NewReader(data))
		if zerr != nil {
			return nil, nil, 0, zerr
		}
		data, err = io.ReadAll(io.LimitReader(r, 16<<20))
	}
	return
}

// Builds what stands in for one subtitle: a text block, or nothing at all.
func (f *textFile) text(t *textTrack, i int, scale int64) []byte {
	c := t.cues[i]
	empty := void(c.size)
	var text string
	head, data, length, err := f.block(t, c)
	if err != nil {
		return empty
	}
	if t.pictures {
		// A picture stays until the next one, or the empty one that clears it.
		text, length = f.recognize(t, i, scale)
	} else {
		text = plainText(string(data))
		if length == 0 {
			length = 5e9 / scale
		}
	}
	if text == "" || length <= 0 {
		return empty
	}
	for {
		body := appendElement(nil, idBlock, append(slices.Clone(head), text...))
		duration := binary.BigEndian.AppendUint32(nil, uint32(min(length, math.MaxUint32)))
		body = appendElement(body, idDuration, bytes.TrimLeft(duration, "\x00"))
		if out := fit(idGroup, body, c.size); out != nil {
			return out
		}
		// Only a block packed smaller than its own text gets here.
		if end := max(strings.LastIndexByte(text, '\n'), strings.LastIndexByte(text, ' ')); end > 0 {
			text = text[:end]
			continue
		}
		short := []rune(text)
		if text = strings.TrimSpace(string(short[:len(short)*3/4])); text == "" {
			return empty
		}
	}
}

// What the screen shows from one cue on. Later cues of an epoch may only change
// colors, or show a picture again that an earlier one brought.
func (f *textFile) screen(t *textTrack, i int) *pgsState {
	first := i
	for ; first > 0 && i-first < 64; first-- {
		if _, data, _, err := f.block(t, t.cues[first]); err == nil && startsEpoch(data) {
			break
		}
	}
	state := &pgsState{}
	for n := first; n <= i; n++ {
		_, data, _, err := f.block(t, t.cues[n])
		if err == nil {
			err = state.decode(data)
		}
		if err != nil && n == i {
			return nil
		}
	}
	return state
}

// Identifies the pictures on screen, whatever their color. Empty if none are.
func (f *textFile) sign(t *textTrack, i int) string {
	c := t.cues[i]
	c.once.Do(func() {
		if state := f.screen(t, i); state != nil {
			c.sign = state.sign()
		}
	})
	return c.sign
}

// Pictures that fade in or out come as a run of cues. The first carries the text
// for all of them, because the others have no room for it.
func (f *textFile) recognize(t *textTrack, i int, scale int64) (string, int64) {
	sign := f.sign(t, i)
	if sign == "" || i > 0 && f.sign(t, i-1) == sign {
		return "", 0
	}
	length := 5e9 / scale
	for n := i + 1; n < len(t.cues); n++ {
		length = min(15e9/scale, t.cues[n].time-t.cues[i].time)
		if length == 15e9/scale || f.sign(t, n) != sign {
			break
		}
	}
	picture := f.screen(t, i).render()
	if picture == nil {
		return "", 0
	}
	t.reading.Lock()
	defer t.reading.Unlock()
	text, _ := picture.read(t.languages)
	return tidy(text, t.languages), length
}

var assOverride = regexp.MustCompile(`\{[^}]*\}`)
var assDrawing = regexp.MustCompile(`\{[^}]*\\p[1-9][^}]*\}`)

// ReadOrder, Layer, Style, Name, MarginL, MarginR, MarginV, Effect, Text.
func plainText(event string) string {
	fields := strings.SplitN(strings.TrimRight(event, "\x00"), ",", 9)
	if len(fields) < 9 || assDrawing.MatchString(fields[8]) {
		return ""
	}
	text := assOverride.ReplaceAllString(fields[8], "")
	text = strings.NewReplacer(`\N`, "\n", `\n`, "\n", `\h`, " ", "\r", "").Replace(text)
	var lines []string
	for _, line := range strings.Split(text, "\n") {
		if line = strings.TrimSpace(line); line != "" {
			lines = append(lines, line)
		}
	}
	return strings.Join(lines, "\n")
}

func (f *textFile) ReadAt(p []byte, off int64) (int, error) {
	n, err := f.file.ReadAt(p, off)
	end := off + int64(n)
	i, _ := slices.BinarySearchFunc(f.patches, off, func(p *patch, off int64) int { return cmp.Compare(p.offset+p.size, off+1) })
	for ; i < len(f.patches) && f.patches[i].offset < end; i++ {
		c := f.patches[i]
		data := c.bytes()
		if from := off - c.offset; from >= 0 {
			if from < int64(len(data)) {
				copy(p[:n], data[from:])
			}
		} else {
			copy(p[-from:n], data)
		}
	}
	f.ahead(end)
	return n, err
}

func (f *textFile) offsetAt(clock int64) int64 {
	for _, t := range f.tracks {
		for _, c := range t.cues {
			if c.time >= clock {
				return c.offset
			}
		}
	}
	return 0
}

func (f *textFile) ahead(at int64) {
	for {
		select {
		case f.wake <- at:
			return
		default:
		}
		select { // Replaces an older place.
		case <-f.wake:
		default:
		}
	}
}

// Prepares the pictures shortly ahead of what the TV is reading.
func (f *textFile) readAhead() {
	const reach = 96 << 20
	var at int64
	for {
		select {
		case <-f.done:
			return
		case at = <-f.wake:
		}
		i, _ := slices.BinarySearchFunc(f.patches, at, func(p *patch, at int64) int { return cmp.Compare(p.offset, at) })
		for ; i < len(f.patches) && f.patches[i].offset < at+reach; i++ {
			select {
			case <-f.done:
				return
			case at = <-f.wake:
				i, _ = slices.BinarySearchFunc(f.patches, at, func(p *patch, at int64) int { return cmp.Compare(p.offset, at) })
				if i == len(f.patches) {
					continue
				}
			default:
			}
			f.patches[i].bytes()
		}
	}
}

func (f *textFile) close() { f.once.Do(func() { close(f.done) }) }
