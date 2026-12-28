package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"time"
)

// Byte seeking, original content, streaming transfer.
const features = "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"

// The usual type first, then names that receivers use for the same container.
var contentTypes = map[string][]string{
	".mp4": {"video/mp4"}, ".m4v": {"video/mp4", "video/x-m4v", "video/m4v"},
	".mov":  {"video/quicktime", "video/mp4"},
	".mkv":  {"video/x-matroska", "video/x-mkv", "video/matroska"},
	".avi":  {"video/x-msvideo", "video/avi", "video/x-divx", "video/divx"},
	".webm": {"video/webm"},
	".ts":   {"video/mp2t", "video/vnd.dlna.mpeg-tts", "video/mp2ts", "video/m2ts", "video/mpeg"},
	".mts":  {"video/mp2t", "video/mts", "video/vnd.dlna.mpeg-tts", "video/m2ts", "video/mp2ts", "video/mpeg"},
	".m2ts": {"video/vnd.dlna.mpeg-tts", "video/m2ts", "video/mp2t", "video/mp2ts", "video/mpeg"},
	".mpg":  {"video/mpeg", "video/mp2p"}, ".mpeg": {"video/mpeg", "video/mp2p"},
	".vob": {"video/mpeg", "video/mp2p", "video/dvd"}, ".flv": {"video/x-flv", "video/flv"},
	".wmv":  {"video/x-ms-wmv", "video/x-ms-asf"},
	".rmvb": {"application/vnd.rn-realmedia-vbr", "application/vnd.rn-realmedia", "video/x-pn-realvideo"},
	".ogv":  {"video/ogg"}, ".3gp": {"video/3gpp"}, ".mxf": {"application/mxf"},
}

// Receivers may refuse a file whose type is missing from the list they declare.
// Falls back to the usual type, with listed false, when nothing on it matches.
func contentType(ext string, sink []string) (mime string, listed bool) {
	names := contentTypes[ext]
	if len(names) == 0 {
		return "", false
	}
	for _, name := range names {
		if slices.Contains(sink, name) {
			return name, true
		}
	}
	return names[0], len(sink) == 0
}

// An empty list accepts everything.
func parseSink(list string) []string {
	var types []string
	for _, entry := range strings.Split(list, ",") {
		part := strings.SplitN(strings.TrimSpace(entry), ":", 4)
		if len(part) != 4 || part[0] != "http-get" && part[0] != "*" {
			continue
		}
		mime, _, _ := strings.Cut(strings.ToLower(part[2]), ";")
		if mime == "*" || mime == "video/*" {
			return nil
		}
		types = append(types, strings.TrimSpace(mime))
	}
	return types
}

type stream struct {
	file                  *os.File
	text                  *textFile // replaces subtitles that TVs cannot draw, or nil
	plain                 bool      // set when that was needed but not possible
	info                  os.FileInfo
	server                *http.Server
	path, uri, mime, peer string
	listed                bool
	requested             atomic.Bool
	read                  atomic.Int64 // Unix nanoseconds of the last read by the TV.
}

func openStream(ctx context.Context, local, peer string, m media, sink []string) (*stream, error) {
	path := m.File
	ext := strings.ToLower(filepath.Ext(path))
	mime, listed := contentType(ext, sink)
	if mime == "" {
		return nil, errors.New("不支持这种文件类型。")
	}
	file, err := os.Open(path)
	if err != nil {
		return nil, errors.New("无法读取影片，请检查文件权限。")
	}
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
		file.Close()
		return nil, errors.New("请选择可读取的视频文件。")
	}
	var text *textFile
	plain := false
	if ext == ".mkv" {
		// Without its subtitles converted the film still plays as it is.
		text, err = openText(ctx, file, info.Size(), m.Position)
		plain = err != nil
	}
	listener, err := net.Listen("tcp4", net.JoinHostPort(local, "0"))
	if err != nil {
		if text != nil {
			text.close()
		}
		file.Close()
		return nil, errors.New("当前网络已变化，请重新搜索电视。")
	}
	s := &stream{file: file, text: text, plain: plain, info: info, peer: peer, mime: mime, listed: listed, path: "/" + rand.Text() + ext}
	s.uri = "http://" + listener.Addr().String() + s.path
	s.server = &http.Server{Handler: s, ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 45 * time.Second, MaxHeaderBytes: 32 << 10}
	go s.server.Serve(listener)
	return s, nil
}

func (s *stream) close() {
	s.server.Close()
	if s.text != nil {
		s.text.close()
	}
	s.file.Close()
}

func (s *stream) lastRead() time.Time { return time.Unix(0, s.read.Load()) }

type trackedFile struct {
	*io.SectionReader
	read *atomic.Int64
}

func (f trackedFile) Read(p []byte) (int, error) {
	f.read.Store(time.Now().UnixNano())
	return f.SectionReader.Read(p)
}

func (s *stream) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	peer, _, _ := net.SplitHostPort(r.RemoteAddr)
	if peer != s.peer || r.URL.Path != s.path || (r.Method != http.MethodGet && r.Method != http.MethodHead) {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", s.mime)
	w.Header().Set("transferMode.dlna.org", "Streaming")
	w.Header().Set("contentFeatures.dlna.org", features)
	w.Header().Set("realTimeInfo.dlna.org", "DLNA.ORG_TLAG=*")
	if r.Method == http.MethodGet {
		s.requested.Store(true)
	}
	// One open descriptor per session. Parallel seeks never share a file offset.
	var source io.ReaderAt = s.file
	if s.text != nil {
		source = s.text
	}
	data := trackedFile{io.NewSectionReader(source, 0, s.info.Size()), &s.read}
	http.ServeContent(w, r, s.path, s.info.ModTime(), data)
}

func clock(seconds int) string {
	return fmt.Sprintf("%02d:%02d:%02d", seconds/3600, seconds/60%60, seconds%60)
}

func (s *stream) metadata(title string, duration float64) string {
	var text bytes.Buffer
	xml.EscapeText(&text, []byte(title))
	length := ""
	if duration > 0 {
		length = ` duration="` + clock(int(duration)) + `.000"`
	}
	return fmt.Sprintf(`<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="1" parentID="0" restricted="1"><dc:title>%s</dc:title><upnp:class>object.item.videoItem</upnp:class><res protocolInfo="http-get:*:%s:%s" size="%d"%s>%s</res></item></DIDL-Lite>`,
		text.String(), s.mime, features, s.info.Size(), length, s.uri)
}
