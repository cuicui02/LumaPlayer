package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/huin/goupnp/ssdp"
)

const transport = "urn:schemas-upnp-org:service:AVTransport:"
const renderer = "urn:schemas-upnp-org:device:MediaRenderer:1"

const rendering = "urn:schemas-upnp-org:service:RenderingControl:"
const connection = "urn:schemas-upnp-org:service:ConnectionManager:"

type service struct{ Type, Control, Info string }

// ID stays the same when a TV restarts on another port or address. Volume and
// Formats are optional services, absent on some receivers.
type device struct {
	ID, Name, Address, Local, Control, Service string
	Volume, Formats                            *service
}

func private(ip net.IP) bool {
	return ip.To4() != nil && (ip.IsPrivate() || ip.IsLinkLocalUnicast()) &&
		!ip.Equal(net.IPv4(169, 254, 169, 254))
}

func endpoint(base *url.URL, ref, peer string) *url.URL {
	if strings.TrimSpace(ref) == "" {
		return nil
	}
	u, err := base.Parse(strings.TrimSpace(ref))
	if err != nil || u.Scheme != "http" || u.User != nil || u.Hostname() != peer {
		return nil
	}
	return u
}

// Keep the UDP sender address. A LOCATION header alone is not proof that the
// responder owns an HTTP endpoint. Bind multicast explicitly on multi-NIC Macs.
type searchSocket struct {
	lan   *net.IPNet
	found func(*url.URL)
}

func (s searchSocket) DoWithContext(req *http.Request, count int) ([]*http.Response, error) {
	c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: s.lan.IP})
	if err != nil {
		return nil, err
	}
	defer c.Close()
	raw, err := c.SyscallConn()
	if err != nil {
		return nil, err
	}
	var bindErr error
	if err = raw.Control(func(fd uintptr) {
		bindErr = syscall.SetsockoptInet4Addr(int(fd), syscall.IPPROTO_IP, syscall.IP_MULTICAST_IF, [4]byte(s.lan.IP.To4()))
	}); err != nil {
		return nil, err
	}
	if bindErr != nil {
		return nil, bindErr
	}
	deadline, _ := req.Context().Deadline()
	if err = c.SetDeadline(deadline); err != nil {
		return nil, err
	}
	dst, err := net.ResolveUDPAddr("udp4", req.Host)
	if err != nil {
		return nil, err
	}
	// Receivers spread their replies over MX seconds. A home has few of them.
	req.Header["MX"] = []string{"1"}
	var buf bytes.Buffer
	fmt.Fprintf(&buf, "%s * HTTP/1.1\r\n", req.Method)
	if err = req.Header.Write(&buf); err != nil {
		return nil, err
	}
	buf.WriteString("\r\n")
	if _, err = c.WriteToUDP(buf.Bytes(), dst); err != nil {
		return nil, err
	}
	// Repeats cover lost packets and TVs that need a moment to wake their network.
	go func() {
		for i := 1; i < count; i++ {
			time.Sleep(time.Duration(i) * 400 * time.Millisecond)
			if _, err := c.WriteToUDP(buf.Bytes(), dst); err != nil {
				return
			}
		}
	}()
	var replies []*http.Response
	var packet [8192]byte
	for len(replies) < 256 {
		n, from, err := c.ReadFromUDP(packet[:])
		if err != nil {
			if e, ok := err.(net.Error); ok && e.Timeout() {
				break
			}
			return nil, err
		}
		if r := s.reply(req, packet[:n], from.IP); r != nil {
			replies = append(replies, r)
			if u, err := r.Location(); err == nil {
				s.found(u)
			}
		}
	}
	return replies, nil
}

func (s searchSocket) reply(req *http.Request, packet []byte, peer net.IP) *http.Response {
	if !private(peer) || !s.lan.Contains(peer) || s.lan.IP.Equal(peer) {
		return nil
	}
	r, err := http.ReadResponse(bufio.NewReader(bytes.NewReader(packet)), req)
	if err != nil || r.StatusCode != 200 {
		return nil
	}
	r.Body.Close()
	if endpoint(&url.URL{}, r.Header.Get("Location"), peer.String()) == nil {
		return nil
	}
	// Some TVs return a higher service version than the search target.
	if validService(r.Header.Get("ST")) && len(req.Header["ST"]) == 1 && req.Header["ST"][0] == transport+"1" {
		r.Header.Set("ST", transport+"1")
	}
	if st := req.Header["ST"]; len(st) != 1 || r.Header.Get("ST") != st[0] {
		return nil
	}
	return r
}

type description struct {
	ID       string `xml:"UDN"`
	Name     string `xml:"friendlyName"`
	Services []struct {
		Type    string `xml:"serviceType"`
		Control string `xml:"controlURL"`
		Info    string `xml:"SCPDURL"`
	} `xml:"serviceList>service"`
	Children []description `xml:"deviceList>device"`
}

func validService(t string) bool {
	return t == transport+"1" || t == transport+"2" || t == transport+"3"
}

func parseDevices(data io.Reader, location *url.URL, local string) []device {
	var root struct {
		Base   string      `xml:"URLBase"`
		Device description `xml:"device"`
	}
	if xml.NewDecoder(io.LimitReader(data, 512<<10)).Decode(&root) != nil {
		return nil
	}
	host := location.Hostname()
	base := location
	if b := endpoint(location, root.Base, host); b != nil {
		base = b
	}
	var result []device
	queue := []description{root.Device}
	for len(queue) > 0 {
		d := queue[0]
		queue = append(queue[1:], d.Children...)
		item := device{ID: strings.TrimSpace(d.ID), Name: strings.Join(strings.Fields(d.Name), " "), Address: host, Local: local}
		if item.Name == "" || len(item.Name) > 256 {
			item.Name = "DLNA " + host
		}
		for _, svc := range d.Services {
			t := strings.TrimSpace(svc.Type)
			u := endpoint(base, svc.Control, host)
			if u == nil {
				continue
			}
			extra := &service{Type: t, Control: u.String()}
			if info := endpoint(base, svc.Info, host); info != nil {
				extra.Info = info.String()
			}
			switch {
			case validService(t) && item.Control == "":
				item.Control, item.Service = u.String(), t
			case strings.HasPrefix(t, rendering):
				item.Volume = extra
			case strings.HasPrefix(t, connection):
				item.Formats = extra
			}
		}
		if item.Control != "" {
			result = append(result, item)
		}
	}
	return result
}

// No proxies, redirects or DNS lookups for endpoints supplied by other devices.
func client(local string) *http.Client {
	dialer := net.Dialer{LocalAddr: &net.TCPAddr{IP: net.ParseIP(local)}}
	return &http.Client{
		Timeout:       3 * time.Second,
		Transport:     &http.Transport{DialContext: dialer.DialContext, DisableCompression: true, MaxResponseHeaderBytes: 64 << 10, IdleConnTimeout: 20 * time.Second},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
}

// Calls found with the whole list each time a receiver turns up, so the picker
// does not have to wait for the slowest one.
func discover(found func([]device)) error {
	ifaces, err := net.Interfaces()
	if err != nil {
		return err
	}
	var wg sync.WaitGroup
	var mu sync.Mutex
	list := []device{}
	seen := map[string]bool{}
	scanned := false
	inspect := func(u *url.URL, local string) {
		c := client(local)
		defer c.CloseIdleConnections()
		var devices []device
		resp, err := c.Get(u.String())
		if err == nil {
			defer resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				devices = parseDevices(resp.Body, u, local)
			}
		}
		mu.Lock()
		defer mu.Unlock()
		if err != nil {
			delete(seen, u.String()) // The next reply tries again.
			return
		}
		added := false
		for _, d := range devices {
			if !slices.ContainsFunc(list, func(o device) bool { return o.Control == d.Control }) {
				list = append(list, d)
				added = true
			}
		}
		if added {
			slices.SortFunc(list, func(a, b device) int { return strings.Compare(a.Name+a.Control, b.Name+b.Control) })
			found(list)
		}
	}
	for _, iface := range ifaces {
		if iface.Flags&(net.FlagUp|net.FlagMulticast) != net.FlagUp|net.FlagMulticast ||
			iface.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
			continue
		}
		addrs, _ := iface.Addrs()
		for _, a := range addrs {
			lan, ok := a.(*net.IPNet)
			if !ok || !private(lan.IP) {
				continue
			}
			socket := searchSocket{lan, func(u *url.URL) {
				mu.Lock()
				defer mu.Unlock()
				if !seen[u.String()] && len(seen) < 48 {
					seen[u.String()] = true
					wg.Go(func() { inspect(u, lan.IP.String()) })
				}
			}}
			for _, target := range []string{renderer, transport + "1"} {
				wg.Go(func() {
					ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
					defer cancel()
					if _, err := ssdp.RawSearch(ctx, socket, target, 3); err == nil {
						mu.Lock()
						scanned = true
						mu.Unlock()
					}
				})
			}
		}
	}
	wg.Wait()
	if !scanned {
		return errors.New("请连接局域网，并在系统设置中允许 Luma 访问本地网络。")
	}
	return nil
}
