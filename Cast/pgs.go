package main

import (
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
)

// Blu-ray subtitles (PGS) are pictures. Each Matroska block holds one display
// set, which may reuse palettes and objects of earlier sets in its epoch.
type pgsState struct {
	palettes map[byte]*[256]pgsColor
	objects  map[uint16]*pgsObject
	shown    []pgsPlacement
	palette  byte
}

type pgsColor struct{ luma, alpha byte }
type pgsObject struct {
	width, height int
	rle           []byte
}
type pgsPlacement struct {
	object uint16
	x, y   int
}

// Dark text on white, the way text recognition likes it.
type picture struct {
	width, height int
	gray          []byte
}

var errPGS = errors.New("damaged picture subtitle")

func (s *pgsState) decode(data []byte) error {
	for len(data) >= 3 {
		kind, size := data[0], int(binary.BigEndian.Uint16(data[1:]))
		if len(data) < 3+size {
			return errPGS
		}
		b := data[3 : 3+size]
		data = data[3+size:]
		switch kind {
		case 0x16: // Presentation composition.
			if len(b) < 11 {
				return errPGS
			}
			if b[7] == 0x80 || s.objects == nil {
				s.palettes, s.objects = map[byte]*[256]pgsColor{}, map[uint16]*pgsObject{}
			}
			s.palette, s.shown = b[9], nil
			count := int(b[10])
			for b = b[11:]; count > 0; count-- {
				if len(b) < 8 {
					return errPGS
				}
				s.shown = append(s.shown, pgsPlacement{binary.BigEndian.Uint16(b), int(binary.BigEndian.Uint16(b[4:])), int(binary.BigEndian.Uint16(b[6:]))})
				step := 8
				if b[3]&0x80 != 0 {
					step = 16
				}
				if len(b) < step {
					return errPGS
				}
				b = b[step:]
			}
		case 0x14: // Palette.
			if len(b) < 2 || s.palettes == nil {
				return errPGS
			}
			p := s.palettes[b[0]]
			if p == nil {
				p = new([256]pgsColor)
				s.palettes[b[0]] = p
			}
			for e := b[2:]; len(e) >= 5; e = e[5:] {
				p[e[0]] = pgsColor{e[1], e[4]}
			}
		case 0x15: // Object, possibly in several parts.
			if len(b) < 4 || s.objects == nil {
				return errPGS
			}
			id := binary.BigEndian.Uint16(b)
			if b[3]&0x80 != 0 {
				if len(b) < 11 {
					return errPGS
				}
				s.objects[id] = &pgsObject{int(binary.BigEndian.Uint16(b[7:])), int(binary.BigEndian.Uint16(b[9:])), append([]byte(nil), b[11:]...)}
			} else if o := s.objects[id]; o != nil {
				o.rle = append(o.rle, b[4:]...)
			}
		}
	}
	return nil
}

func startsEpoch(data []byte) bool {
	return len(data) > 10 && data[0] == 0x16 && data[10] == 0x80
}

// How opaque the text is, which changes while it fades.
func (s *pgsState) opacity() (most byte) {
	if colors := s.palettes[s.palette]; colors != nil {
		for _, c := range colors {
			most = max(most, c.alpha)
		}
	}
	return
}

func (s *pgsState) sign() string {
	if s.opacity() < 8 {
		return ""
	}
	hash := sha256.New()
	found := false
	for _, p := range s.shown {
		if o := s.objects[p.object]; o != nil {
			fmt.Fprintln(hash, o.width, o.height, len(o.rle))
			hash.Write(o.rle)
			found = true
		}
	}
	if !found {
		return ""
	}
	return string(hash.Sum(nil))
}

func (s *pgsState) render() *picture {
	const margin = 24
	left, top, right, bottom := 1<<30, 1<<30, 0, 0
	for _, p := range s.shown {
		if o := s.objects[p.object]; o != nil {
			left, top = min(left, p.x), min(top, p.y)
			right, bottom = max(right, p.x+o.width), max(bottom, p.y+o.height)
		}
	}
	colors := s.palettes[s.palette]
	opacity := int(s.opacity())
	if opacity < 8 || right <= left || bottom <= top || right-left > 8192 || bottom-top > 8192 || colors == nil {
		return nil
	}
	pic := &picture{width: right - left + 2*margin, height: bottom - top + 2*margin}
	pic.gray = make([]byte, pic.width*pic.height)
	for i := range pic.gray {
		pic.gray[i] = 255
	}
	// The outline is black and the letters are not, however dim their color.
	var ink [256]byte
	for i, c := range colors {
		level := min(255, max(0, int(c.luma)-28)*5)
		ink[i] = 255 - byte(level*int(c.alpha)/opacity)
	}
	seen := false
	for _, p := range s.shown {
		o := s.objects[p.object]
		if o == nil {
			continue
		}
		x, y := 0, 0
		for b := o.rle; len(b) > 0 && y < o.height; {
			color, run := b[0], 1
			b = b[1:]
			if color == 0 {
				if len(b) == 0 {
					break
				}
				flags := b[0]
				b = b[1:]
				if flags == 0 {
					x, y = 0, y+1
					continue
				}
				run = int(flags & 0x3f)
				if flags&0x40 != 0 {
					if len(b) == 0 {
						break
					}
					run = run<<8 | int(b[0])
					b = b[1:]
				}
				if flags&0x80 != 0 {
					if len(b) == 0 {
						break
					}
					color = b[0]
					b = b[1:]
				}
			}
			row := (p.y-top+margin+y)*pic.width + p.x - left + margin
			for ; run > 0 && x < o.width; run, x = run-1, x+1 {
				if v := ink[color]; v < 255 {
					pic.gray[row+x] = v
					seen = true
				}
			}
		}
	}
	if !seen {
		return nil
	}
	return pic
}
