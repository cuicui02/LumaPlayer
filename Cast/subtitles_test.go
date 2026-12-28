package main

import (
	"bytes"
	"compress/zlib"
	"encoding/binary"
	"image/png"
	"io"
	"math/rand/v2"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

func join2(parts ...[]byte) []byte { return bytes.Join(parts, nil) }

func num(id uint32, v uint64) []byte {
	return appendElement(nil, id, binary.BigEndian.AppendUint64(nil, v))
}

func segment(kind byte, body []byte) []byte {
	return append(binary.BigEndian.AppendUint16([]byte{kind}, uint16(len(body))), body...)
}

// Encodes the test picture the way a Blu-ray does: palette, runs, two parts.
func pgsPicture(t testing.TB) []byte {
	file, err := os.Open("testdata/line.png")
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	img, err := png.Decode(file)
	if err != nil {
		t.Fatal(err)
	}
	w, h := img.Bounds().Dx(), img.Bounds().Dy()
	var rle []byte
	for y := range h {
		for x := 0; x < w; {
			shade := func(x int) byte { r, _, _, _ := img.At(x, y).RGBA(); return byte(r >> 12) }
			c, run := shade(x), 1
			for x+run < w && shade(x+run) == c {
				run++
			}
			x += run
			flag := byte(0x80)
			if c == 0 {
				flag = 0
			}
			if c != 0 && run < 3 {
				rle = append(rle, bytes.Repeat([]byte{c}, run)...)
				continue
			}
			if run < 64 {
				rle = append(rle, 0, flag|byte(run))
			} else {
				rle = append(rle, 0, flag|0x40|byte(run>>8), byte(run))
			}
			if c != 0 {
				rle = append(rle, c)
			}
		}
		rle = append(rle, 0, 0)
	}
	size := len(rle) + 4
	first := join2([]byte{0, 0, 0, 0x80, 0, byte(size >> 8), byte(size), byte(w >> 8), byte(w), byte(h >> 8), byte(h)}, rle[:3000])
	return join2(pgsScreen(0x80, true), pgsPalette(40), segment(0x15, first),
		segment(0x15, join2([]byte{0, 0, 0, 0x40}, rle[3000:])), segment(0x80, nil))
}

func pgsPalette(alpha byte) []byte {
	palette := []byte{0, 0}
	for i := byte(1); i < 16; i++ {
		palette = append(palette, i, 16+i*14, 128, 128, alpha)
	}
	return segment(0x14, palette)
}

// A set of its own only moves or clears what an earlier one defined.
func pgsScreen(state byte, shown bool) []byte {
	body := []byte{7, 128, 4, 56, 16, 0, 1, state, 0, 0, 0}
	if shown {
		body[10] = 1
		body = append(body, 0, 0, 0, 0, 2, 128, 3, 132)
	}
	return segment(0x16, body)
}

func deflate(b []byte) []byte {
	var out bytes.Buffer
	w := zlib.NewWriter(&out)
	w.Write(b)
	w.Close()
	return out.Bytes()
}

type fixture struct{ index, checksum, count bool }

const scripted = `0,0,Default,,0,0,0,,{\fad(200,200)\b1}你好，世界\N{\fs30}Hello, world.`

func film(t testing.TB, o fixture) []byte {
	crc := func() []byte {
		if o.checksum {
			return appendElement(nil, idCRC, []byte{1, 2, 3, 4})
		}
		return nil
	}
	track := func(n byte, kind byte, codec string, extra ...[]byte) []byte {
		return appendElement(nil, idTrack, join2(num(idNumber, uint64(n)), num(idUID, uint64(n)+100),
			appendElement(nil, 0x83, []byte{kind}), appendElement(nil, idCodec, []byte(codec)),
			appendElement(nil, idLanguage, []byte("chi")), join2(extra...)))
	}
	packed := appendElement(nil, idEncodings, appendElement(nil, idEncoding, appendElement(nil, idComp, num(idAlgo, 0))))
	tracks := appendElement(nil, idTracks, join2(crc(),
		track(1, 1, "V_MPEGH/ISO/HEVC", appendElement(nil, idPrivate, bytes.Repeat([]byte{9}, 90))),
		track(2, 17, "S_HDMV/PGS", appendElement(nil, idName, []byte("简英双语")), packed),
		track(3, 17, "S_TEXT/ASS", appendElement(nil, idPrivate, []byte("[Script Info]\nScriptType: v4.00+\n"))),
		track(4, 17, "S_TEXT/UTF8"), track(5, 17, "S_VOBSUB")))
	tags := []byte(nil)
	if o.count {
		for n, frames := range map[uint64]string{102: "5", 103: "2"} {
			tags = append(tags, appendElement(nil, idTag, join2(appendElement(nil, idTargets, num(idTagUID, n)),
				appendElement(nil, idSimpleTag, join2(appendElement(nil, idTagName, []byte("NUMBER_OF_FRAMES")), appendElement(nil, idTagString, []byte(frames))))))...)
		}
		tags = appendElement(nil, idTags, tags)
	}
	random := rand.New(rand.NewPCG(1, 2))
	video := func(at int) []byte {
		b := make([]byte, 40000)
		for i := range b {
			b[i] = byte(random.Uint32())
		}
		return appendElement(nil, idSimple, join2([]byte{0x81, byte(at >> 8), byte(at), 0x80}, b))
	}
	simple := func(track byte, at int, data []byte) []byte {
		return appendElement(nil, idSimple, join2([]byte{0x80 | track, byte(at >> 8), byte(at), 0x80}, data))
	}
	group := func(track byte, at int, length uint64, data []byte) []byte {
		return appendElement(nil, idGroup, join2(appendElement(nil, idBlock, join2([]byte{0x80 | track, byte(at >> 8), byte(at), 0}, data)), num(idDuration, length)))
	}
	head := join2(appendElement(nil, idInfo, num(idScale, 1e6)), tracks)
	seek := func(id uint32, at int) []byte {
		return appendElement(nil, idSeek, join2(num(idSeekID, uint64(id)), num(idSeekPos, uint64(at))))
	}
	start := len(appendElement(nil, idSeekHead, join2(seek(idCues, 0), seek(idTags, 0))))
	at := start + len(head) + len(tags)
	var clusters, cues []byte
	for n, blocks := range [][][]byte{
		{video(0), simple(2, 500, deflate(pgsPicture(t))), simple(2, 600, deflate(join2(pgsScreen(0, true), pgsPalette(255)))), video(1000), group(3, 1500, 2000, []byte(scripted)), simple(4, 1600, []byte("原样"))},
		{video(0), simple(2, 100, deflate(pgsScreen(0, false))), video(500), simple(2, 700, deflate(pgsScreen(0, true))), simple(2, 2200, deflate(pgsScreen(0, false))), group(3, 2500, 900, []byte(`1,0,Sign,,0,0,0,,{\p1}m 0 0 l 100 0{\p0}`)), video(3000)},
	} {
		body := join2(crc(), num(idTimestamp, uint64(n)*5000))
		for _, b := range blocks {
			e, _ := parseHeader(b, 0)
			data := b[e.body:]
			if e.id == idGroup {
				inner, _ := parseHeader(data, 0)
				data = data[inner.body:]
			}
			if o.index && data[0] != 0x81 {
				cues = append(cues, appendElement(nil, idCuePoint, join2(num(idCueTime, uint64(n)*5000+uint64(binary.BigEndian.Uint16(data[1:]))),
					appendElement(nil, idCuePlace, join2(num(idCueTrack, uint64(data[0]&0x7f)), num(idCueCluster, uint64(at+len(clusters))), num(idCueOffset, uint64(len(body)))))))...)
			}
			body = append(body, b...)
		}
		clusters = append(clusters, appendElement(nil, idCluster, body)...)
	}
	index := []byte(nil)
	seeks := join2(seek(idTags, start+len(head)), seek(idCues, at+len(clusters)))
	if o.index {
		index = appendElement(nil, idCues, cues)
	}
	return join2(appendElement(nil, idEBML, appendElement(nil, 0x4282, []byte("matroska"))),
		appendElement(nil, idSegment, join2(appendElement(nil, idSeekHead, seeks), head, tags, clusters, index)))
}

type shown struct {
	track      uint64
	at, length int64
	text       string
}

// Reads the file back as a TV would, checking the structure on the way.
func readBack(t *testing.T, b []byte) (codecs []string, texts []shown, media [][]byte) {
	check := func(err error) {
		if err != nil {
			t.Fatal("damaged structure", err)
		}
	}
	check(children(b, func(e element, b []byte) {
		if e.id != idSegment {
			return
		}
		check(children(b, func(e element, b []byte) {
			var clock int64
			if e.id != idTracks && e.id != idCluster {
				return
			}
			check(children(b, func(e element, b []byte) {
				block, length := []byte(nil), int64(0)
				switch e.id {
				case idCRC:
					t.Fatal("stale checksum")
				case idTrack:
					check(children(b, func(e element, b []byte) {
						if e.id == idCodec {
							codecs = append(codecs, string(b))
						}
					}))
				case idTimestamp:
					clock = int64(number(b))
				case idSimple:
					block = b
				case idGroup:
					check(children(b, func(e element, b []byte) {
						if e.id == idBlock {
							block = b
						} else if e.id == idDuration {
							length = int64(number(b))
						}
					}))
				}
				if len(block) == 0 {
					return
				}
				if n := uint64(block[0] & 0x7f); n == 1 {
					media = append(media, block)
				} else {
					texts = append(texts, shown{n, clock + int64(binary.BigEndian.Uint16(block[1:])), length, string(block[4:])})
				}
			}))
		}))
	}))
	return
}

func TestSubtitles(t *testing.T) {
	for name, o := range map[string]fixture{"index": {true, true, true}, "no index": {false, true, false}, "uncounted": {true, false, false}} {
		t.Run(name, func(t *testing.T) {
			source := film(t, o)
			path := filepath.Join(t.TempDir(), "film.mkv")
			if err := os.WriteFile(path, source, 0o600); err != nil {
				t.Fatal(err)
			}
			s, err := openStream(t.Context(), loopback, loopback, media{File: path}, nil)
			if err != nil || s.text == nil || s.plain {
				t.Fatal("not converted", err)
			}
			defer s.close()
			resp, err := http.Get(s.uri)
			if err != nil {
				t.Fatal(err)
			}
			got, _ := io.ReadAll(resp.Body)
			resp.Body.Close()
			if len(got) != len(source) {
				t.Fatal("length changed", len(got), len(source))
			}
			codecs, texts, pictures := readBack(t, got)
			if !slices.Equal(codecs, []string{"V_MPEGH/ISO/HEVC", "S_TEXT/UTF8", "S_TEXT/UTF8", "S_TEXT/UTF8", "S_VOBSUB"}) {
				t.Fatal(codecs)
			}
			line := "今晚的月色真美 我们走吧\nI'll ask Hughie. The moon is lovely tonight."
			want := []shown{{2, 500, 4600, line}, {3, 1500, 2000, "你好，世界\nHello, world."}, {4, 1600, 0, "原样"}, {2, 5700, 1500, "今晚的月色真美"}}
			if !slices.Equal(texts, want) {
				t.Fatalf("%+v", texts)
			}
			if _, _, original := readBackMedia(source); !slices.EqualFunc(pictures, original, bytes.Equal) || len(pictures) != 5 {
				t.Fatal("video changed")
			}
			// Any range must match the whole file.
			for _, p := range s.text.patches {
				for _, at := range []int64{p.offset - 3, p.offset + 1, p.offset + p.size - 2} {
					b := make([]byte, 9)
					if n, _ := s.text.ReadAt(b, at); !bytes.Equal(b[:n], got[at:at+int64(n)]) {
						t.Fatal("range differs at", at)
					}
				}
			}
		})
	}
}

func readBackMedia(b []byte) (_, _ any, media [][]byte) {
	children(b, func(e element, b []byte) {
		if e.id == idSegment {
			children(b, func(e element, b []byte) {
				if e.id == idCluster {
					children(b, func(e element, b []byte) {
						if e.id == idSimple && b[0] == 0x81 {
							media = append(media, b)
						}
					})
				}
			})
		}
	})
	return
}

// A damaged film is served as it is, never with a crash or a different length.
func TestDamaged(t *testing.T) {
	source := film(t, fixture{true, true, true})
	random := rand.New(rand.NewPCG(3, 4))
	head := bytes.Index(source, []byte{0x1F, 0x43, 0xB6, 0x75})
	began := time.Now()
	converted := 0
	for n := 0; time.Since(began) < 3*time.Second; n++ {
		b := slices.Clone(source)
		if n%5 == 0 {
			b = b[:random.IntN(len(b))]
		}
		for range 1 + random.IntN(4) {
			if len(b) > 0 {
				at := random.IntN(len(b))
				if n%2 == 0 {
					at = random.IntN(min(len(b), head))
				}
				b[at] = byte(random.Uint32())
			}
		}
		f, err := openText(t.Context(), bytes.NewReader(b), int64(len(b)), 0)
		if err != nil || f == nil {
			continue
		}
		f.close()
		converted++
		for _, p := range f.patches {
			if int64(len(p.bytes())) > p.size {
				t.Fatal("grew", n)
			}
		}
	}
	if converted == 0 {
		t.Fatal("nothing was converted")
	}
}

func FuzzPGS(f *testing.F) {
	f.Add(pgsPicture(f))
	f.Add(pgsScreen(0, true))
	f.Fuzz(func(t *testing.T, b []byte) {
		var s pgsState
		s.decode(b)
		s.render()
	})
}

func TestTidy(t *testing.T) {
	for in, want := range map[string]string{
		"算我一个\n- Okay， ''m in.":                           "算我一个\n- Okay, I'm in.",
		"一搞什么？一他想道歉\n- What the fuck？- He wants to talk.": "-搞什么？ -他想道歉\n- What the fuck? - He wants to talk.",
		"-是的一很聪明\n- So smart.- So we're done.":            "-是的 -很聪明\n- So smart. - So we're done.",
		"一个人也没有\nNobody at all.":                          "一个人也没有\nNobody at all.",
		"土兵男孩 领土兵力\n• l... don't know •":                  "士兵男孩 领土兵力\n♪ I... don't know ♪",
	} {
		if got := tidy(in, "zh-Hans,en-US"); got != want {
			t.Errorf("%q", got)
		}
	}
	if got := tidy("Où est l'homme ？", "fr-FR,en-US"); got != "Où est l'homme?" {
		t.Errorf("%q", got)
	}
	if got := plainText(strings.Replace(scripted, "{", `{\an8`, 1)); got != "你好，世界\nHello, world." {
		t.Errorf("%q", got)
	}
}
