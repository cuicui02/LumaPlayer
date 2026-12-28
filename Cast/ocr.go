package main

/*
#cgo CFLAGS: -fobjc-arc -mmacosx-version-min=15.0
#cgo LDFLAGS: -framework CoreGraphics -framework Foundation -framework Vision -mmacosx-version-min=15.0
#include <stdlib.h>
#include "ocr.h"
*/
import "C"

import (
	"bytes"
	"cmp"
	"errors"
	"fmt"
	"slices"
	"strings"
	"unsafe"
)

type piece struct {
	top, height, left float64
	text              string
}

// Reads the picture with the text recognition built into macOS. Nothing leaves
// this Mac.
func (p *picture) read(languages string) (string, error) {
	pieces, err := p.recognize(languages)
	if err != nil {
		return "", err
	}
	const english = "en-US"
	rows := arrange(pieces)
	if languages != english && strings.HasSuffix(languages, english) {
		// English on its own is read more reliably without a second alphabet.
		for from := 0; from < len(rows); from++ {
			to := from
			for to < len(rows) && !east(join(rows[to])) {
				to++
			}
			if to == from {
				continue
			}
			top, bottom := 0, p.height
			if from > 0 {
				top = p.between(rows[from-1], rows[from])
			}
			if to < len(rows) {
				bottom = p.between(rows[to-1], rows[to])
			}
			if again, err := p.band(top, bottom).recognize(english); err == nil && len(again) > 0 {
				better := arrange(again)
				rows = slices.Replace(rows, from, to, better...)
				to = from + len(better)
			}
			from = to
		}
	}
	var lines []string
	for _, row := range rows {
		lines = append(lines, join(row))
	}
	return strings.Join(lines, "\n"), nil
}

// The emptiest line of pixels between two rows of text, in case they are close.
func (p *picture) between(above, below []piece) int {
	middle := func(row []piece) int { return int((row[0].top + row[0].height/2) * float64(p.height)) }
	best, least := 0, 1<<30
	from, to := max(0, middle(above)), min(p.height, middle(below))
	for y := from; y < to; y++ {
		ink := 0
		for _, v := range p.gray[y*p.width : (y+1)*p.width] {
			ink += 255 - int(v)
		}
		if ink < least {
			best, least = y, ink
		}
	}
	if least == 1<<30 {
		return from
	}
	return best
}

// Part of the picture with a white border, which recognition needs.
func (p *picture) band(top, bottom int) *picture {
	const margin = 24
	b := &picture{width: p.width, height: max(0, bottom-top) + 2*margin}
	b.gray = bytes.Repeat([]byte{255}, b.width*b.height)
	if bottom > top {
		copy(b.gray[margin*b.width:], p.gray[top*p.width:bottom*p.width])
	}
	return b
}

func (p *picture) recognize(languages string) ([]piece, error) {
	list := C.CString(languages)
	defer C.free(unsafe.Pointer(list))
	out := C.lumaRecognize(unsafe.Pointer(&p.gray[0]), C.int(p.width), C.int(p.height), list)
	if out == nil {
		return nil, errors.New("text recognition is unavailable")
	}
	defer C.free(unsafe.Pointer(out))
	var pieces []piece
	for _, line := range strings.Split(C.GoString(out), "\n") {
		var a piece
		fields := strings.SplitN(line, " ", 4)
		if len(fields) != 4 {
			continue
		}
		fmt.Sscan(strings.Join(fields[:3], " "), &a.top, &a.height, &a.left)
		a.text = strings.TrimSpace(fields[3])
		pieces = append(pieces, a)
	}
	return pieces, nil
}

// Pieces side by side, such as two speakers, share a row.
func arrange(pieces []piece) [][]piece {
	slices.SortFunc(pieces, func(a, b piece) int { return cmp.Compare(a.top+a.height/2, b.top+b.height/2) })
	var rows [][]piece
	for _, p := range pieces {
		if n := len(rows); n > 0 {
			last := rows[n-1][0]
			if p.top+p.height/2 < last.top+last.height*0.75 {
				rows[n-1] = append(rows[n-1], p)
				continue
			}
		}
		rows = append(rows, []piece{p})
	}
	for _, row := range rows {
		slices.SortFunc(row, func(a, b piece) int { return cmp.Compare(a.left, b.left) })
	}
	return rows
}

func join(row []piece) string {
	var words []string
	for _, p := range row {
		words = append(words, p.text)
	}
	return strings.Join(words, "  ")
}
