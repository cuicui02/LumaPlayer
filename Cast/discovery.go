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
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/huin/goupnp/ssdp"
)

const transport = "urn:schemas-upnp-org:service:AVTransport:"
const renderer = "urn:schemas-upnp-org:device:MediaRenderer:1"

type device struct {
	Name, Address, Local, Control, Service string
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
type searchSocket struct{ lan *net.IPNet }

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
	var buf bytes.Buffer
	fmt.Fprintf(&buf, "%s * HTTP/1.1\r\n", req.Method)
	if err = req.Header.Write(&buf); err != nil {
		return nil, err
	}
	buf.WriteString("\r\n")
	for i := 0; i < count; i++ {
		if i > 0 {
			time.Sleep(180 * time.Millisecond)
		}
		if _, err = c.WriteToUDP(buf.Bytes(), dst); err != nil {
			return nil, err
		}
	}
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
	return r
}

type description struct {
	Name     string `xml:"friendlyName"`
	Services []struct {
		Type    string `xml:"serviceType"`
		Control string `xml:"controlURL"`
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
		for _, svc := range d.Services {
			t := strings.TrimSpace(svc.Type)
			u := endpoint(base, svc.Control, host)
			if !validService(t) || u == nil {
				continue
			}
			name := strings.Join(strings.Fields(d.Name), " ")
			if name == "" || len(name) > 256 {
				name = "DLNA " + host
			}
			result = append(result, device{name, host, local, u.String(), t})
			break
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

func discover() ([]device, error) {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	var wg sync.WaitGroup
	var mu sync.Mutex
	found := map[string]device{}
	seen := map[string]bool{}
	scanned := false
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
			for _, target := range []string{renderer, transport + "1"} {
				wg.Go(func() {
					ctx, cancel := context.WithTimeout(context.Background(), 2400*time.Millisecond)
					defer cancel()
					responses, err := ssdp.RawSearch(ctx, searchSocket{lan}, target, 2)
					if err != nil {
						return
					}
					mu.Lock()
					scanned = true
					for _, r := range responses {
						u, err := r.Location()
						if err != nil || seen[u.String()] || len(seen) >= 48 {
							continue
						}
						seen[u.String()] = true
						wg.Go(func() {
							local := lan.IP.String()
							c := client(local)
							defer c.CloseIdleConnections()
							resp, err := c.Get(u.String())
							if err != nil {
								return
							}
							defer resp.Body.Close()
							if resp.StatusCode != http.StatusOK {
								return
							}
							devices := parseDevices(resp.Body, u, local)
							mu.Lock()
							defer mu.Unlock()
							for _, d := range devices {
								found[d.Control] = d
							}
						})
					}
					mu.Unlock()
				})
			}
		}
	}
	wg.Wait()
	if !scanned {
		return nil, errors.New("请连接局域网，并在系统设置中允许 Luma 访问本地网络。")
	}
	list := []device{}
	for _, d := range found {
		list = append(list, d)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].Name < list[j].Name })
	return list, nil
}
