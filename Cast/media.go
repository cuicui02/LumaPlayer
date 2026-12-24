package main

import (
	"bytes"
	"crypto/rand"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"
)

// Byte seeking, original content, streaming transfer.
const features = "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"

var contentTypes = map[string]string{
	".mp4": "video/mp4", ".m4v": "video/mp4", ".mov": "video/quicktime", ".mkv": "video/x-matroska",
	".avi": "video/x-msvideo", ".webm": "video/webm", ".ts": "video/mp2t", ".mts": "video/mp2t",
	".m2ts": "video/vnd.dlna.mpeg-tts", ".mpg": "video/mpeg", ".mpeg": "video/mpeg", ".vob": "video/mpeg",
	".flv": "video/x-flv", ".wmv": "video/x-ms-wmv", ".rmvb": "application/vnd.rn-realmedia-vbr",
	".ogv": "video/ogg", ".3gp": "video/3gpp", ".mxf": "application/mxf",
}

type stream struct {
	file                  *os.File
	info                  os.FileInfo
	server                *http.Server
	path, uri, mime, peer string
	requested             atomic.Bool
}

func openStream(local, peer, path string) (*stream, error) {
	ext := strings.ToLower(filepath.Ext(path))
	mime, ok := contentTypes[ext]
	if !ok {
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
	listener, err := net.Listen("tcp4", net.JoinHostPort(local, "0"))
	if err != nil {
		file.Close()
		return nil, errors.New("当前网络已变化，请重新搜索电视。")
	}
	s := &stream{file: file, info: info, peer: peer, mime: mime, path: "/" + rand.Text() + ext}
	s.uri = "http://" + listener.Addr().String() + s.path
	s.server = &http.Server{Handler: s, ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 45 * time.Second, MaxHeaderBytes: 32 << 10}
	go s.server.Serve(listener)
	return s, nil
}

func (s *stream) close() {
	s.server.Close()
	s.file.Close()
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
	data := io.NewSectionReader(s.file, 0, s.info.Size())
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
