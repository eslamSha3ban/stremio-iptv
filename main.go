package main

// IPTV addon for Stremio — single binary, no dependencies.
// Reads an Xtream Codes panel (or a plain M3U playlist) and exposes it to Stremio
// as live channels, movies and series.
//
// Design rule: be gentle with the provider. Every upstream call goes through one
// serialised gate with a minimum gap, results are cached on disk, and the first
// error puts the addon into a long cooldown instead of retrying.

import (
	"bufio"
	"crypto/rand"
	"crypto/sha1"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"html"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	version       = "1.3.12"
	defaultPort   = 7099
	minGap        = 1200 * time.Millisecond // minimum gap between upstream calls
	httpTimeout   = 25 * time.Second
	cooldown      = 30 * time.Minute
	maxBodyBytes  = 48 << 20
	catalogMax    = 3000
	ttlCategories = 24 * time.Hour
	ttlStreams    = 12 * time.Hour
	ttlSeriesInfo = 24 * time.Hour
	ttlIndex      = 30 * 24 * time.Hour

	// the per-category fallback is the heaviest thing the addon can do, so it
	// walks a few categories per pass, slowly, and resumes on the next pass
	fallbackPerPass = 6
	fallbackGap     = 4 * time.Second
	fallbackPause   = 60 * time.Second

	autoSync = 24 * time.Hour

	// the whole-account calls return the entire library, so they get a much
	// longer timeout and a much larger ceiling than the small calls
	imgMaxBytes = 6 << 20
	imgCacheCap = 300 << 20
	imgWorkers  = 4

	bulkTimeout  = 90 * time.Second
	bulkMaxBytes = 200 << 20
	authCool     = 15 * time.Minute
)

// ---------- flexible json scalars ----------

type FlexID string

func (f *FlexID) UnmarshalJSON(b []byte) error {
	s := strings.TrimSpace(string(b))
	s = strings.Trim(s, `"`)
	*f = FlexID(s)
	return nil
}

func (f FlexID) String() string { return string(f) }

// ---------- config ----------

type Config struct {
	Mode     string `json:"mode"` // "xtream" or "m3u"
	Server   string `json:"server"`
	User     string `json:"user"`
	Pass     string `json:"pass"`
	Playlist string `json:"playlist"`
	// Key guards the bookmarkable refresh URL. Generated once and kept in the
	// config so a bookmark survives a reboot.
	Key string `json:"key,omitempty"`
	// LAN opens the listener to the local network. Off by default: when it is
	// on, only /refresh answers to non-local addresses, and only with the key.
	LAN bool `json:"lan,omitempty"`
}

var (
	cfgMu   sync.RWMutex
	cfg     Config
	cfgPath string
	dataDir string
	lastKey string // survives a config reset, so the key never rotates silently
)

func loadConfig() {
	b, err := os.ReadFile(cfgPath)
	if err != nil {
		return
	}
	var c Config
	if json.Unmarshal(b, &c) == nil {
		cfgMu.Lock()
		cfg = c
		cfgMu.Unlock()
		if c.Key != "" {
			lastKey = c.Key
		}
	}
}

func saveConfig(c Config) error {
	if c.Key == "" {
		// keep the existing key, or mint one, so the bookmark URL survives
		c.Key = getCfg().Key
		if c.Key == "" {
			c.Key = lastKey
		}
		if c.Key == "" {
			if buf := make([]byte, 24); func() bool { _, err := rand.Read(buf); return err == nil }() {
				c.Key = hex.EncodeToString(buf)
			}
		}
	}
	b, _ := json.MarshalIndent(c, "", "  ")
	if err := os.WriteFile(cfgPath, b, 0o600); err != nil {
		return err
	}
	cfgMu.Lock()
	cfg = c
	cfgMu.Unlock()
	if c.Key != "" {
		lastKey = c.Key
	}
	return nil
}

func getCfg() Config {
	cfgMu.RLock()
	defer cfgMu.RUnlock()
	return cfg
}

// ensureKey returns the persistent refresh key, creating it on first run.
func ensureKey() string {
	c := getCfg()
	if c.Key != "" || !configured() {
		return c.Key
	}
	b := make([]byte, 24)
	if _, err := rand.Read(b); err != nil {
		return ""
	}
	c.Key = hex.EncodeToString(b)
	saveConfig(c)
	return c.Key
}

func configured() bool {
	c := getCfg()
	if c.Mode == "m3u" {
		return c.Playlist != ""
	}
	return c.Server != "" && c.User != ""
}

// ---------- disk cache ----------

type cacheFile struct {
	Key  string          `json:"key"`
	Exp  int64           `json:"exp"`
	Data json.RawMessage `json:"data"`
}

func cachePath(key string) string {
	h := sha1.Sum([]byte(key))
	return filepath.Join(dataDir, "cache", hex.EncodeToString(h[:])+".json")
}

func cacheGet(key string, ttl time.Duration, out any) bool {
	b, err := os.ReadFile(cachePath(key))
	if err != nil {
		return false
	}
	var cf cacheFile
	if json.Unmarshal(b, &cf) != nil {
		return false
	}
	if time.Now().Unix() > cf.Exp {
		return false
	}
	return json.Unmarshal(cf.Data, out) == nil
}

func cacheSet(key string, v any, ttl time.Duration) {
	data, err := json.Marshal(v)
	if err != nil {
		return
	}
	cf := cacheFile{Key: key, Exp: time.Now().Add(ttl).Unix(), Data: data}
	b, err := json.Marshal(cf)
	if err != nil {
		return
	}
	tmp := cachePath(key) + ".tmp"
	if os.WriteFile(tmp, b, 0o600) == nil {
		os.Rename(tmp, cachePath(key))
	}
}

// clearCache deletes every cache file whose stored key starts with one of the
// given prefixes ("" matches everything). It never touches config or the panel.
func clearCache(prefixes []string) int {
	dir := filepath.Join(dataDir, "cache")
	entries, err := os.ReadDir(dir)
	if err != nil {
		return 0
	}
	n := 0
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		full := filepath.Join(dir, e.Name())
		b, err := os.ReadFile(full)
		if err != nil {
			continue
		}
		var cf cacheFile
		if json.Unmarshal(b, &cf) != nil {
			continue
		}
		for _, pre := range prefixes {
			if strings.HasPrefix(cf.Key, pre) {
				if os.Remove(full) == nil {
					n++
				}
				break
			}
		}
	}
	return n
}

func resetIndex() {
	idxMu.Lock()
	defer idxMu.Unlock()
	idx = map[string]metaIndexEntry{}
	idxLoad = true
}

// ---------- upstream gate ----------

type Gate struct {
	mu          sync.Mutex
	gapOverride time.Duration
	last        time.Time
	coolUntil   time.Time
	coolReason  string
	calls       int
	lastErr     string
	lastCallAt  time.Time
	lastAction  string
	userInfo    map[string]any
	loginAt     time.Time
	loginErr    string
}

var gate = &Gate{}

func (g *Gate) setGap(d time.Duration) {
	g.mu.Lock()
	g.gapOverride = d
	g.mu.Unlock()
}

func (g *Gate) cooling() (bool, string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if time.Now().Before(g.coolUntil) {
		return true, g.coolReason
	}
	return false, ""
}

func (g *Gate) trip(reason string) {
	g.tripFor(reason, cooldown)
}

// tripAuth pauses for the shorter auth-specific window. It shares the same
// coolUntil timer as the network cooldown, only with a different duration.
func (g *Gate) tripAuth(reason string) {
	g.tripFor(reason, authCool)
}

func (g *Gate) tripFor(reason string, d time.Duration) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.coolUntil = time.Now().Add(d)
	g.coolReason = reason
	g.lastErr = reason
}

// do performs one upstream GET through the gate. It records what happened but
// never trips the cooldown, so a caller can decide whether a refusal is a
// policy answer (fall back) or a real problem (stop everything).
func (g *Gate) do(rawurl, action string) ([]byte, int, error) {
	g.mu.Lock()
	if time.Now().Before(g.coolUntil) {
		r := g.coolReason
		g.mu.Unlock()
		return nil, 0, fmt.Errorf("addon paused after an error from your server: %s", r)
	}
	gap := minGap
	if g.gapOverride > 0 {
		gap = g.gapOverride
	}
	if d := gap - time.Since(g.last); d > 0 {
		time.Sleep(d)
	}
	g.last = time.Now()
	g.mu.Unlock()

	req, err := http.NewRequest("GET", rawurl, nil)
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("User-Agent", "StremioIPTV/"+version)
	cl := &http.Client{Timeout: httpTimeout}
	resp, err := cl.Do(req)

	if err != nil {
		// never let the request URL (it carries the username and password) reach
		// a log, the status page or the setup page
		msg := err.Error()
		if ue, ok := err.(*url.Error); ok {
			msg = ue.Op + ": " + ue.Err.Error()
		}
		g.mu.Lock()
		g.calls++
		g.lastCallAt = time.Now()
		g.lastAction = action
		g.lastErr = msg
		g.mu.Unlock()
		return nil, 0, fmt.Errorf("%s", msg)
	}

	g.mu.Lock()
	g.calls++
	g.lastCallAt = time.Now()
	g.lastAction = action
	g.mu.Unlock()
	defer resp.Body.Close()
	body, rerr := io.ReadAll(io.LimitReader(resp.Body, maxBodyBytes))
	if rerr != nil {
		return nil, resp.StatusCode, rerr
	}
	return body, resp.StatusCode, nil
}

// doBulk is the whole-account variant: long timeout, large ceiling, truncation
// detection, and no cooldown trip — the caller decides what a failure means.
func (g *Gate) doBulk(rawurl, action string) ([]byte, int, time.Duration, bool, error) {
	g.mu.Lock()
	if time.Now().Before(g.coolUntil) {
		r := g.coolReason
		g.mu.Unlock()
		return nil, 0, 0, false, fmt.Errorf("addon paused after an error from your server: %s", r)
	}
	if d := minGap - time.Since(g.last); d > 0 {
		time.Sleep(d)
	}
	g.last = time.Now()
	g.mu.Unlock()

	started := time.Now()
	req, err := http.NewRequest("GET", rawurl, nil)
	if err != nil {
		return nil, 0, 0, false, err
	}
	req.Header.Set("User-Agent", "StremioIPTV/"+version)
	cl := &http.Client{Timeout: bulkTimeout}
	resp, err := cl.Do(req)
	elapsed := time.Since(started)

	g.mu.Lock()
	g.calls++
	g.lastCallAt = time.Now()
	g.lastAction = action
	g.mu.Unlock()

	if err != nil {
		msg := err.Error()
		if ue, ok := err.(*url.Error); ok {
			msg = ue.Op + ": " + ue.Err.Error()
		}
		g.mu.Lock()
		g.lastErr = msg
		g.mu.Unlock()
		return nil, 0, elapsed, false, fmt.Errorf("%s", msg)
	}
	defer resp.Body.Close()
	body, rerr := io.ReadAll(io.LimitReader(resp.Body, bulkMaxBytes+1))
	elapsed = time.Since(started)
	if rerr != nil {
		return nil, resp.StatusCode, elapsed, false, rerr
	}
	truncated := int64(len(body)) > bulkMaxBytes
	if truncated {
		body = body[:bulkMaxBytes]
	}
	return body, resp.StatusCode, elapsed, truncated, nil
}

func (g *Gate) fetch(rawurl, action string) ([]byte, error) {
	body, status, err := g.do(rawurl, action)
	if err != nil {
		if !strings.Contains(err.Error(), "addon paused") {
			g.trip("network error: " + err.Error())
		}
		return nil, err
	}
	if status != 200 {
		reason := fmt.Sprintf("server answered HTTP %d", status)
		if status == 401 || status == 403 {
			reason = "السيرفر رفض الطلب (HTTP " + strconv.Itoa(status) + "). اتأكد من اليوزر والباسورد، ولو شغال على VPN جرّب من غيره"
			g.tripAuth(reason)
			return nil, fmt.Errorf("%s", reason)
		}
		if status == 429 {
			reason = "server rate-limited us (HTTP 429)"
		}
		g.trip(reason)
		return nil, fmt.Errorf("%s", reason)
	}
	low := strings.ToLower(string(body))
	if len(body) < 2000 {
		for _, m := range []string{"banned", "blocked", "too many", "maximum connections", "not allowed"} {
			if strings.Contains(low, m) {
				g.trip("server says: " + strings.TrimSpace(strings.Join(strings.Fields(string(body)), " ")))
				return nil, fmt.Errorf("server refused: %s", m)
			}
		}
	}
	g.mu.Lock()
	g.lastErr = ""
	g.mu.Unlock()
	return body, nil
}

// logLine writes one diagnostic line to stdout, which is addon.log under launchd.
func logLine(format string, args ...any) {
	fmt.Printf("[%s] %s\n", time.Now().Format("2006-01-02 15:04:05"), fmt.Sprintf(format, args...))
}

// snippet returns a short, credential-free view of a response body.
func snippet(b []byte) string {
	t := strings.Join(strings.Fields(string(b)), " ")
	for _, m := range []string{"password=", "username="} {
		if i := strings.Index(strings.ToLower(t), m); i >= 0 {
			j := i + len(m)
			for j < len(t) && t[j] != '&' && t[j] != ' ' {
				j++
			}
			t = t[:i+len(m)] + "***" + t[j:]
		}
	}
	if len(t) > 200 {
		t = t[:200]
	}
	return t
}

func bindAddr() string {
	if getCfg().LAN {
		return "0.0.0.0"
	}
	return "127.0.0.1"
}

// lanIP returns the Mac's current private IPv4 address, preferring en0.
func lanIP() string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	var fallback string
	for _, ifc := range ifaces {
		if ifc.Flags&net.FlagUp == 0 || ifc.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := ifc.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			ipnet, ok := a.(*net.IPNet)
			if !ok {
				continue
			}
			ip4 := ipnet.IP.To4()
			if ip4 == nil || ip4.IsLoopback() {
				continue
			}
			if !(ip4[0] == 10 || (ip4[0] == 172 && ip4[1] >= 16 && ip4[1] <= 31) || (ip4[0] == 192 && ip4[1] == 168)) {
				continue
			}
			if strings.HasPrefix(ifc.Name, "en") {
				return ip4.String()
			}
			if fallback == "" {
				fallback = ip4.String()
			}
		}
	}
	return fallback
}

// lanPrefix is the secret path segment that carries the addon endpoints to the
// local network. Stremio resolves its resource URLs relative to the manifest
// URL, so the prefix survives every request it makes.
func lanPrefix() string {
	key := getCfg().Key
	if key == "" {
		return ""
	}
	return "/t/" + key
}

// guard keeps the local network on a short leash. Loopback is always allowed.
// A non-local caller may reach /refresh (which checks the key itself) and the
// addon endpoints, but only underneath the secret /t/<key>/ prefix. The setup
// page, /status.json, /key and everything else stay local-only.
func guard(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host, _, err := net.SplitHostPort(r.RemoteAddr)
		if err != nil {
			host = r.RemoteAddr
		}
		loop := host == "127.0.0.1" || host == "::1" || host == "localhost"
		if loop {
			next.ServeHTTP(w, r)
			return
		}
		if !getCfg().LAN {
			denyLAN(w)
			return
		}
		if r.URL.Path == "/refresh" {
			next.ServeHTTP(w, r)
			return
		}
		if pre := lanPrefix(); pre != "" && strings.HasPrefix(r.URL.Path, pre+"/") {
			r2 := new(http.Request)
			*r2 = *r
			u2 := *r.URL
			u2.Path = strings.TrimPrefix(r.URL.Path, pre)
			r2.URL = &u2
			r2.Header = r.Header.Clone()
			r2.Header.Set("X-Addon-Prefix", pre)
			next.ServeHTTP(w, r2)
			return
		}
		denyLAN(w)
	})
}

func denyLAN(w http.ResponseWriter) {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.WriteHeader(http.StatusForbidden)
	fmt.Fprint(w, "غير متاح من الشبكة")
}

func serverBase() string {
	s := strings.TrimRight(getCfg().Server, "/")
	if !strings.HasPrefix(s, "http://") && !strings.HasPrefix(s, "https://") {
		s = "http://" + s
	}
	return s
}

func (g *Gate) api(params url.Values) ([]byte, error) {
	c := getCfg()
	q := url.Values{}
	q.Set("username", c.User)
	q.Set("password", c.Pass)
	for k, v := range params {
		q[k] = v
	}
	action := params.Get("action")
	if action == "" {
		action = "login"
	}
	return g.fetch(serverBase()+"/player_api.php?"+q.Encode(), action)
}

// apiTry is api() without the cooldown trip, for capability probes.
func (g *Gate) apiTry(params url.Values) ([]byte, int, error) {
	c := getCfg()
	q := url.Values{}
	q.Set("username", c.User)
	q.Set("password", c.Pass)
	for k, v := range params {
		q[k] = v
	}
	action := params.Get("action")
	if action == "" {
		action = "login"
	}
	return g.do(serverBase()+"/player_api.php?"+q.Encode(), action)
}

// apiBulk is api() for the whole-account calls.
func (g *Gate) apiBulk(params url.Values) ([]byte, int, time.Duration, bool, error) {
	c := getCfg()
	q := url.Values{}
	q.Set("username", c.User)
	q.Set("password", c.Pass)
	for k, v := range params {
		q[k] = v
	}
	return g.doBulk(serverBase()+"/player_api.php?"+q.Encode(), params.Get("action"))
}

// noCatRefused remembers that this panel refuses the whole-account endpoints.
func noCatRefused(kind string) bool {
	var v bool
	return cacheGet("nocat:"+kind, 720*time.Hour, &v) && v
}

func markNoCat(kind string) {
	cacheSet("nocat:"+kind, true, 720*time.Hour)
}

type accountCache struct {
	Info map[string]any `json:"info"`
	At   int64          `json:"at"`
}

// loadAccount shows the last known account info without touching the panel.
func loadAccount() {
	var ac accountCache
	if !cacheGet("account", 7*24*time.Hour, &ac) || ac.Info == nil {
		return
	}
	gate.mu.Lock()
	gate.userInfo = ac.Info
	gate.loginAt = time.Unix(ac.At, 0)
	gate.mu.Unlock()
}

// loginInfo does exactly one upstream call and remembers the account info.
func loginInfo() (map[string]any, error) {
	body, err := gate.api(url.Values{})
	if err != nil {
		gate.mu.Lock()
		gate.loginErr = err.Error()
		gate.mu.Unlock()
		return nil, err
	}
	var out struct {
		UserInfo map[string]any `json:"user_info"`
		Server   map[string]any `json:"server_info"`
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("server did not answer like an Xtream panel")
	}
	if out.UserInfo == nil {
		return nil, fmt.Errorf("server did not return account info — check the address and the login")
	}
	if s, ok := out.UserInfo["auth"].(float64); ok && s == 0 {
		return nil, fmt.Errorf("login refused — username or password is wrong")
	}
	if s, ok := out.UserInfo["status"].(string); ok && s != "" && s != "Active" {
		return nil, fmt.Errorf("account status is %s", s)
	}
	gate.mu.Lock()
	gate.userInfo = out.UserInfo
	gate.loginAt = time.Now()
	gate.loginErr = ""
	gate.mu.Unlock()
	cacheSet("account", accountCache{Info: out.UserInfo, At: time.Now().Unix()}, 7*24*time.Hour)
	return out.UserInfo, nil
}

// ---------- xtream data ----------

type Category struct {
	ID   string `json:"category_id"`
	Name string `json:"category_name"`
}

type LiveStream struct {
	Name       string `json:"name"`
	StreamID   FlexID `json:"stream_id"`
	Icon       string `json:"stream_icon"`
	CategoryID FlexID `json:"category_id"`
	StreamType string `json:"stream_type"`
	Num        FlexID `json:"num"`
}

type VodStream struct {
	Name     string `json:"name"`
	StreamID FlexID `json:"stream_id"`
	Icon     string `json:"stream_icon"`
	Rating   string `json:"rating"`
	Ext      string `json:"container_extension"`
	CatID    FlexID `json:"category_id"`
	Plot     string `json:"plot"`
}

type SeriesItem struct {
	Name     string `json:"name"`
	SeriesID FlexID `json:"series_id"`
	Cover    string `json:"cover"`
	Plot     string `json:"plot"`
	Genre    string `json:"genre"`
	Rating   string `json:"rating"`
	Release  string `json:"releaseDate"`
	CatID    FlexID `json:"category_id"`
}

type Episode struct {
	ID         FlexID `json:"id"`
	Title      string `json:"title"`
	Ext        string `json:"container_extension"`
	Season     FlexID `json:"season"`
	EpisodeNum FlexID `json:"episode_num"`
}

type SeriesInfo struct {
	Info struct {
		Name    string `json:"name"`
		Plot    string `json:"plot"`
		Cover   string `json:"cover"`
		Genre   string `json:"genre"`
		Rating  string `json:"rating"`
		Release string `json:"releaseDate"`
	} `json:"info"`
	Episodes map[string][]Episode `json:"episodes"`
}

func categories(kind string) ([]Category, error) {
	key := "cats:" + kind
	var out []Category
	if cacheGet(key, ttlCategories, &out) {
		return out, nil
	}
	action := map[string]string{
		"live":   "get_live_categories",
		"vod":    "get_vod_categories",
		"series": "get_series_categories",
	}[kind]
	body, err := gate.api(url.Values{"action": {action}})
	if err != nil {
		return nil, err
	}
	var raw []struct {
		ID   FlexID `json:"category_id"`
		Name string `json:"category_name"`
	}
	if err := json.Unmarshal(body, &raw); err != nil {
		return nil, fmt.Errorf("unexpected category list")
	}
	for _, c := range raw {
		if strings.TrimSpace(c.Name) == "" {
			continue
		}
		out = append(out, Category{ID: string(c.ID), Name: c.Name})
	}
	cacheSet(key, out, ttlCategories)
	return out, nil
}

func liveStreams(catID string) ([]LiveStream, error) {
	key := "live:" + catID
	var out []LiveStream
	if cacheGet(key, ttlStreams, &out) {
		return out, nil
	}
	body, err := gate.api(url.Values{"action": {"get_live_streams"}, "category_id": {catID}})
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("unexpected channel list")
	}
	cacheSet(key, out, ttlStreams)
	return out, nil
}

func vodStreams(catID string) ([]VodStream, error) {
	key := "vod:" + catID
	var out []VodStream
	if cacheGet(key, ttlStreams, &out) {
		return out, nil
	}
	body, err := gate.api(url.Values{"action": {"get_vod_streams"}, "category_id": {catID}})
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("unexpected movie list")
	}
	cacheSet(key, out, ttlStreams)
	return out, nil
}

func seriesList(catID string) ([]SeriesItem, error) {
	key := "ser:" + catID
	var out []SeriesItem
	if cacheGet(key, ttlStreams, &out) {
		return out, nil
	}
	body, err := gate.api(url.Values{"action": {"get_series"}, "category_id": {catID}})
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("unexpected series list")
	}
	cacheSet(key, out, ttlStreams)
	return out, nil
}

func seriesInfo(seriesID string) (*SeriesInfo, error) {
	key := "serinfo:" + seriesID
	var out SeriesInfo
	if cacheGet(key, ttlSeriesInfo, &out) {
		return &out, nil
	}
	body, err := gate.api(url.Values{"action": {"get_series_info"}, "series_id": {seriesID}})
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("unexpected series details")
	}
	cacheSet(key, out, ttlSeriesInfo)
	return &out, nil
}

// ---------- m3u mode ----------

type m3uEntry struct {
	Name  string
	Logo  string
	Group string
	URL   string
}

func m3uPlaylist() ([]m3uEntry, error) {
	c := getCfg()
	key := "m3u:" + c.Playlist
	var out []m3uEntry
	if cacheGet(key, ttlStreams, &out) {
		return out, nil
	}
	body, err := gate.fetch(c.Playlist, "playlist")
	if err != nil {
		return nil, err
	}
	sc := bufio.NewScanner(strings.NewReader(string(body)))
	sc.Buffer(make([]byte, 0, 1<<20), 8<<20)
	var cur m3uEntry
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		if strings.HasPrefix(line, "#EXTINF") {
			cur = m3uEntry{}
			attrs := line
			if i := strings.Index(line, ","); i >= 0 {
				cur.Name = strings.TrimSpace(line[i+1:])
				attrs = line[:i]
			}
			cur.Logo = m3uAttr(attrs, "tvg-logo")
			cur.Group = m3uAttr(attrs, "group-title")
			if cur.Group == "" {
				cur.Group = "Others"
			}
			continue
		}
		if strings.HasPrefix(line, "#") {
			continue
		}
		if cur.Name == "" {
			continue
		}
		cur.URL = line
		out = append(out, cur)
		cur = m3uEntry{}
	}
	cacheSet(key, out, ttlStreams)
	return out, nil
}

func m3uAttr(line, name string) string {
	i := strings.Index(line, name+"=")
	if i < 0 {
		return ""
	}
	rest := line[i+len(name)+1:]
	if strings.HasPrefix(rest, `"`) {
		rest = rest[1:]
		if j := strings.Index(rest, `"`); j >= 0 {
			return rest[:j]
		}
		return rest
	}
	if j := strings.Index(rest, " "); j >= 0 {
		return rest[:j]
	}
	return rest
}

// ---------- meta index (id -> display info) ----------

type metaIndexEntry struct {
	Name  string `json:"n"`
	Logo  string `json:"l"`
	Desc  string `json:"d"`
	Group string `json:"g"`
}

var (
	idxMu   sync.Mutex
	idx     map[string]metaIndexEntry
	idxLoad bool
)

func idxInit() {
	if idxLoad {
		return
	}
	idx = map[string]metaIndexEntry{}
	var disk map[string]metaIndexEntry
	if cacheGet("meta-index", ttlIndex, &disk) {
		idx = disk
	}
	idxLoad = true
}

func idxPut(id string, e metaIndexEntry) {
	idxMu.Lock()
	idxInit()
	idx[id] = e
	idxMu.Unlock()
}

func idxGet(id string) (metaIndexEntry, bool) {
	idxMu.Lock()
	defer idxMu.Unlock()
	idxInit()
	e, ok := idx[id]
	return e, ok
}

func idxFlush() {
	idxMu.Lock()
	defer idxMu.Unlock()
	idxInit()
	cacheSet("meta-index", idx, ttlIndex)
}

// ---------- addon objects ----------

func liveURL(id string) string {
	c := getCfg()
	return fmt.Sprintf("%s/live/%s/%s/%s.m3u8", serverBase(), url.PathEscape(c.User), url.PathEscape(c.Pass), id)
}

func liveTSURL(id string) string {
	c := getCfg()
	return fmt.Sprintf("%s/live/%s/%s/%s.ts", serverBase(), url.PathEscape(c.User), url.PathEscape(c.Pass), id)
}

func vodURL(id, ext string) string {
	c := getCfg()
	if ext == "" {
		ext = "mp4"
	}
	return fmt.Sprintf("%s/movie/%s/%s/%s.%s", serverBase(), url.PathEscape(c.User), url.PathEscape(c.Pass), id, ext)
}

func epURL(id, ext string) string {
	c := getCfg()
	if ext == "" {
		ext = "mp4"
	}
	return fmt.Sprintf("%s/series/%s/%s/%s.%s", serverBase(), url.PathEscape(c.User), url.PathEscape(c.Pass), id, ext)
}

func manifest() map[string]any {
	genres := func(kind string) []string {
		var out []string
		if getCfg().Mode == "m3u" {
			if kind != "live" {
				return nil
			}
			entries, err := m3uPlaylist()
			if err != nil {
				return nil
			}
			seen := map[string]bool{}
			for _, e := range entries {
				if !seen[e.Group] {
					seen[e.Group] = true
					out = append(out, e.Group)
				}
			}
			sort.Strings(out)
			return out
		}
		cats, err := categories(kind)
		if err != nil {
			return nil
		}
		for _, c := range cats {
			out = append(out, c.Name)
		}
		return out
	}

	mkCatalog := func(typ, id, name, kind string) map[string]any {
		c := map[string]any{"type": typ, "id": id, "name": name}
		extra := []any{}
		if g := genres(kind); len(g) > 0 {
			extra = append(extra, map[string]any{"name": "genre", "isRequired": false, "options": g})
		}
		extra = append(extra, map[string]any{"name": "search", "isRequired": false}, map[string]any{"name": "skip"})
		c["extra"] = extra
		return c
	}

	catalogs := []any{
		mkCatalog("tv", "iptv-live", "IPTV Live", "live"),
		mkCatalog("channel", "iptv-live-ch", "IPTV Live", "live"),
	}
	if getCfg().Mode != "m3u" {
		catalogs = append(catalogs,
			mkCatalog("movie", "iptv-movies", "IPTV Movies", "vod"),
			mkCatalog("series", "iptv-series", "IPTV Series", "series"),
		)
	}
	return map[string]any{
		"id":          "org.eslam.iptv",
		"version":     version,
		"name":        "IPTV",
		"description": "قنواتك وأفلامك ومسلسلاتك من سيرفر IPTV بتاعك جوه Stremio.",
		"types":       []string{"tv", "channel", "movie", "series"},
		"resources":   []string{"catalog", "meta", "stream"},
		"idPrefixes":  []string{"iptv:"},
		"catalogs":    catalogs,
		"behaviorHints": map[string]any{
			"configurable": false,
		},
	}
}

func metaPreview(id, typ, name, poster, desc, group string) map[string]any {
	if poster == "" {
		poster = ""
	}
	m := map[string]any{
		"id":          id,
		"type":        typ,
		"name":        name,
		"poster":      poster,
		"description": desc,
	}
	if typ == "tv" || typ == "channel" {
		m["posterShape"] = "square"
		m["logo"] = poster
		m["behaviorHints"] = map[string]any{"isLive": true}
	}
	if group != "" {
		m["genres"] = []string{group}
	}
	return m
}

// ---------- content index ----------
// Xtream's whole-account endpoints (get_live_streams / get_vod_streams /
// get_series with no category_id) return every item with its category_id in a
// single response, so the index costs one request per kind instead of one per
// category. Per-category fetching stays as a fallback for panels that refuse
// the whole-account call.

type indexItem struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Logo string `json:"logo"`
	Cat  string `json:"cat"`
	Ext  string `json:"ext,omitempty"`
	Plot string `json:"plot,omitempty"`
}

type kindIndex struct {
	Kind    string      `json:"kind"`
	Built   int64       `json:"built"`
	Partial bool        `json:"partial,omitempty"`
	Done    []string    `json:"done,omitempty"`
	Total   int         `json:"total,omitempty"`
	Items   []indexItem `json:"items"`
}

type loadedIndex struct {
	idx  *kindIndex
	norm []string
}

const indexMaxAge = 3 * time.Hour

var (
	kiMu      sync.Mutex
	kiMem     = map[string]*loadedIndex{}
	kiRefresh = map[string]bool{}
)

var arReplacer = strings.NewReplacer(
	"أ", "ا", "إ", "ا", "آ", "ا", "ٱ", "ا",
	"ة", "ه", "ى", "ي", "ئ", "ي", "ؤ", "و",
)

// normalizeName folds Arabic letter variants, drops diacritics and tatweel and
// case-folds latin, so a search for "بيت" also finds "بَيْت" and "أفلام" finds "افلام".
func normalizeName(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	s = arReplacer.Replace(s)
	var b strings.Builder
	for _, r := range s {
		switch {
		case r >= 0x064B && r <= 0x065F: // harakat
			continue
		case r == 0x0670: // superscript alef
			continue
		case r == 0x0640: // tatweel
			continue
		}
		b.WriteRune(r)
	}
	return strings.Join(strings.Fields(b.String()), " ")
}

func kindFor(typ string) string {
	switch typ {
	case "movie":
		return "vod"
	case "series":
		return "series"
	default:
		return "live"
	}
}

func makeLoaded(ki *kindIndex) *loadedIndex {
	li := &loadedIndex{idx: ki, norm: make([]string, len(ki.Items))}
	for i, it := range ki.Items {
		li.norm[i] = normalizeName(it.Name)
	}
	return li
}

func buildKindIndex(kind string) (*kindIndex, error) {
	if getCfg().Mode == "m3u" {
		if kind != "live" {
			return nil, fmt.Errorf("M3U mode has live channels only")
		}
		entries, err := m3uPlaylist()
		if err != nil {
			return nil, err
		}
		ki := &kindIndex{Kind: kind, Built: time.Now().Unix()}
		for i, e := range entries {
			ki.Items = append(ki.Items, indexItem{ID: strconv.Itoa(i), Name: e.Name, Logo: e.Logo, Cat: e.Group})
		}
		if len(ki.Items) == 0 {
			return nil, fmt.Errorf("the playlist came back empty")
		}
		cacheSet("index:"+kind, ki, 720*time.Hour)
		return ki, nil
	}

	cats, _ := categories(kind) // cached 24 h; only needed for category names
	catName := map[string]string{}
	for _, c := range cats {
		catName[c.ID] = c.Name
	}

	ki := &kindIndex{Kind: kind, Built: time.Now().Unix()}
	action := map[string]string{"live": "get_live_streams", "vod": "get_vod_streams", "series": "get_series"}[kind]

	var wholeBody []byte
	if !noCatRefused(kind) {
		body, status, elapsed, truncated, err := gate.apiBulk(url.Values{"action": {action}})
		switch {
		case err != nil:
			logLine("[bulk] kind=%s FAILED err=%q elapsed=%dms (falling back for this pass, no cooldown)", kind, err.Error(), elapsed.Milliseconds())
		case status == 200 && truncated:
			logLine("[bulk] kind=%s status=200 TRUNCATED at %d MB elapsed=%dms", kind, bulkMaxBytes>>20, elapsed.Milliseconds())
		case status == 200:
			wholeBody = body
			logLine("[bulk] kind=%s status=200 bytes=%d elapsed=%dms", kind, len(body), elapsed.Milliseconds())
		case status == 401 || status == 403:
			logLine("[bulk] kind=%s status=%d AUTH body=%q", kind, status, snippet(body))
			gate.tripAuth("السيرفر رفض الطلب (HTTP " + strconv.Itoa(status) + ")")
			return nil, fmt.Errorf("auth refused")
		case status == 429:
			logLine("[bulk] kind=%s status=429 RATE LIMITED body=%q", kind, snippet(body))
			gate.trip("server rate-limited us (HTTP 429)")
			return nil, fmt.Errorf("rate limited")
		case status == 400 || status == 404 || status == 501:
			logLine("[bulk] kind=%s status=%d UNSUPPORTED body=%q", kind, status, snippet(body))
			markNoCat(kind)
		default:
			logLine("[bulk] kind=%s status=%d body=%q elapsed=%dms (falling back for this pass)", kind, status, snippet(body), elapsed.Milliseconds())
		}
	}

	if wholeBody != nil {
		var items []indexItem
		switch kind {
		case "live":
			var raw []LiveStream
			if json.Unmarshal(wholeBody, &raw) == nil {
				for _, x := range raw {
					items = append(items, indexItem{ID: string(x.StreamID), Name: x.Name, Logo: x.Icon, Cat: catName[string(x.CategoryID)]})
				}
			}
		case "vod":
			var raw []VodStream
			if json.Unmarshal(wholeBody, &raw) == nil {
				for _, x := range raw {
					items = append(items, indexItem{ID: string(x.StreamID), Name: x.Name, Logo: x.Icon, Cat: catName[string(x.CatID)], Ext: x.Ext, Plot: x.Plot})
				}
			}
		case "series":
			var raw []SeriesItem
			if json.Unmarshal(wholeBody, &raw) == nil {
				for _, x := range raw {
					items = append(items, indexItem{ID: string(x.SeriesID), Name: x.Name, Logo: x.Cover, Cat: catName[string(x.CatID)], Plot: x.Plot})
				}
			}
		}
		if len(items) > 0 {
			ki.Items = items
			cacheSet("index:"+kind, ki, 720*time.Hour)
			logLine("[bulk] kind=%s parsed items=%d", kind, len(items))
			return ki, nil
		}
		// 200 but nothing usable: log it and fall back for this pass only, so the
		// next sync tries the bulk call again instead of writing the panel off
		logLine("[bulk] kind=%s status=200 but parsed 0 items (bytes=%d) — falling back for this pass", kind, len(wholeBody))
	}

	// Fallback: the panel refuses whole-account listing, so walk the categories
	// a few at a time, slowly, resuming where the previous pass stopped.
	prev := &kindIndex{}
	if !cacheGet("index:"+kind, 720*time.Hour, prev) || prev.Kind != kind {
		prev = &kindIndex{Kind: kind}
	}
	ki.Items = append(ki.Items, prev.Items...)
	ki.Done = append(ki.Done, prev.Done...)
	ki.Total = len(cats)
	done := map[string]bool{}
	for _, d := range ki.Done {
		done[d] = true
	}

	gate.setGap(fallbackGap)
	defer gate.setGap(0)

	// the very first pass stays tiny so the first catalog open returns quickly;
	// later passes take more
	perPass := fallbackPerPass
	if len(prev.Items) == 0 {
		perPass = 2
	}

	added := 0
	for _, c := range cats {
		if done[c.ID] {
			continue
		}
		if added >= perPass {
			break
		}
		if cooling, _ := gate.cooling(); cooling {
			break
		}
		var items []indexItem
		var err error
		switch kind {
		case "live":
			var list []LiveStream
			list, err = liveStreams(c.ID)
			for _, x := range list {
				items = append(items, indexItem{ID: string(x.StreamID), Name: x.Name, Logo: x.Icon, Cat: c.Name})
			}
		case "vod":
			var list []VodStream
			list, err = vodStreams(c.ID)
			for _, x := range list {
				items = append(items, indexItem{ID: string(x.StreamID), Name: x.Name, Logo: x.Icon, Cat: c.Name, Ext: x.Ext, Plot: x.Plot})
			}
		case "series":
			var list []SeriesItem
			list, err = seriesList(c.ID)
			for _, x := range list {
				items = append(items, indexItem{ID: string(x.SeriesID), Name: x.Name, Logo: x.Cover, Cat: c.Name, Plot: x.Plot})
			}
		}
		if err != nil {
			break // stop the pass; the next one picks up here
		}
		ki.Items = append(ki.Items, items...)
		ki.Done = append(ki.Done, c.ID)
		done[c.ID] = true
		added++
	}
	logLine("[fallback] kind=%s pass indexed %d categories, total %d", kind, added, len(cats))
	ki.Partial = len(ki.Done) < len(cats)
	ki.Built = time.Now().Unix()
	if len(ki.Items) == 0 && !ki.Partial {
		return nil, fmt.Errorf("no items came back from the panel")
	}
	cacheSet("index:"+kind, ki, 720*time.Hour)
	if ki.Partial {
		// keep walking in the background, with a pause between passes
		time.AfterFunc(fallbackPause, func() { continueIndex(kind) })
	}
	return ki, nil
}

func getKindIndex(kind string) (*loadedIndex, error) {
	kiMu.Lock()
	if li, ok := kiMem[kind]; ok {
		built := li.idx.Built
		partial := li.idx.Partial
		kiMu.Unlock()
		maybeRefreshIndex(kind, built)
		if partial {
			continueIndex(kind)
		}
		return li, nil
	}
	kiMu.Unlock()

	var ki kindIndex
	if cacheGet("index:"+kind, 720*time.Hour, &ki) && len(ki.Items) > 0 {
		li := makeLoaded(&ki)
		kiMu.Lock()
		kiMem[kind] = li
		kiMu.Unlock()
		maybeRefreshIndex(kind, ki.Built)
		if ki.Partial {
			continueIndex(kind)
		}
		return li, nil
	}

	fresh, err := buildKindIndex(kind)
	if err != nil {
		return nil, err
	}
	li := makeLoaded(fresh)
	kiMu.Lock()
	kiMem[kind] = li
	kiMu.Unlock()
	return li, nil
}

// maybeRefreshIndex refreshes in the background once the index is older than
// three hours. A failed refresh keeps the stale copy serving.
func maybeRefreshIndex(kind string, built int64) {
	if time.Since(time.Unix(built, 0)) < indexMaxAge {
		return
	}
	kiMu.Lock()
	if kiRefresh[kind] {
		kiMu.Unlock()
		return
	}
	kiRefresh[kind] = true
	kiMu.Unlock()
	go func() {
		defer func() {
			kiMu.Lock()
			delete(kiRefresh, kind)
			kiMu.Unlock()
		}()
		rebuildKind(kind)
	}()
}

// continueIndex runs one more fallback pass for a partial index.
func continueIndex(kind string) {
	kiMu.Lock()
	if kiRefresh[kind] {
		kiMu.Unlock()
		return
	}
	kiRefresh[kind] = true
	kiMu.Unlock()
	go func() {
		defer func() {
			kiMu.Lock()
			delete(kiRefresh, kind)
			kiMu.Unlock()
		}()
		rebuildKind(kind)
	}()
}

func resetKindIndex(kinds ...string) {
	kiMu.Lock()
	defer kiMu.Unlock()
	if len(kinds) == 0 {
		kiMem = map[string]*loadedIndex{}
		return
	}
	for _, k := range kinds {
		delete(kiMem, k)
	}
}

func searchIndex(li *loadedIndex, query string) []indexItem {
	nq := normalizeName(query)
	if nq == "" {
		return nil
	}
	toks := strings.Fields(nq)
	var prefix, contains []int
	for i, n := range li.norm {
		ok := true
		for _, t := range toks {
			if !strings.Contains(n, t) {
				ok = false
				break
			}
		}
		if !ok {
			continue
		}
		if strings.HasPrefix(n, toks[0]) {
			prefix = append(prefix, i)
		} else {
			contains = append(contains, i)
		}
	}
	hits := append(prefix, contains...)
	if len(hits) > 300 {
		hits = hits[:300]
	}
	out := make([]indexItem, 0, len(hits))
	for _, i := range hits {
		out = append(out, li.idx.Items[i])
	}
	return out
}

func metaFromIndex(r *http.Request, typ string, it indexItem) map[string]any {
	var id string
	if getCfg().Mode == "m3u" {
		id = "iptv:x:" + it.ID
		idxPut(id, metaIndexEntry{Name: it.Name, Logo: it.Logo, Desc: it.Plot, Group: it.Cat})
		return metaPreview(id, typ, it.Name, it.Logo, it.Plot, it.Cat)
	}
	switch kindFor(typ) {
	case "live":
		id = "iptv:l:" + it.ID
	case "vod":
		id = "iptv:m:" + it.ID + ":" + it.Ext
	default:
		id = "iptv:s:" + it.ID
	}
	idxPut(id, metaIndexEntry{Name: it.Name, Logo: it.Logo, Desc: it.Plot, Group: it.Cat})
	poster := it.Logo
	if r != nil {
		poster = imgProxyURL(r, it.Logo)
	}
	return metaPreview(id, typ, it.Name, poster, it.Plot, it.Cat)
}

// catalogMetas answers a catalog page: a genre filter, or a full search across
// the whole kind when Stremio passes a search query. Both come from the local
// index, so neither costs a panel request.
func catalogMetas(r *http.Request, typ, genre, search string, skip int) ([]map[string]any, error) {
	kind := kindFor(typ)
	li, err := getKindIndex(kind)
	if err != nil {
		return nil, err
	}

	var picked []indexItem
	if q := strings.TrimSpace(search); q != "" {
		picked = searchIndex(li, q)
	} else {
		genreName := genre
		if genreName == "" {
			if cats, err := categories(kind); err == nil && len(cats) > 0 {
				genreName = cats[0].Name
			}
		}
		for _, it := range li.idx.Items {
			if genreName == "" || strings.EqualFold(it.Cat, genreName) {
				picked = append(picked, it)
			}
		}
	}

	out := make([]map[string]any, 0, len(picked))
	for _, it := range picked {
		out = append(out, metaFromIndex(r, typ, it))
	}
	idxFlush()
	return paginate(out, skip), nil
}

func paginate(in []map[string]any, skip int) []map[string]any {
	if skip < 0 {
		skip = 0
	}
	if skip >= len(in) {
		return []map[string]any{}
	}
	in = in[skip:]
	if len(in) > catalogMax {
		in = in[:catalogMax]
	}
	return in
}

func metaObject(r *http.Request, typ, id string) (map[string]any, error) {
	e, _ := idxGet(id)
	name := e.Name
	if name == "" {
		name = "IPTV"
	}
	if typ == "series" {
		parts := strings.SplitN(id, ":", 3)
		if len(parts) == 3 {
			info, err := seriesInfo(parts[2])
			if err == nil {
				if info.Info.Name != "" {
					name = info.Info.Name
				}
				if info.Info.Cover != "" {
					e.Logo = info.Info.Cover
				}
				if info.Info.Plot != "" {
					e.Desc = info.Info.Plot
				}
			}
			sp := e.Logo
			if r != nil {
				sp = imgProxyURL(r, e.Logo)
			}
			m := metaPreview(id, "series", name, sp, e.Desc, e.Group)
			var seasons []string
			for s := range info.Episodes {
				seasons = append(seasons, s)
			}
			sort.Slice(seasons, func(i, j int) bool {
				a, _ := strconv.Atoi(seasons[i])
				b, _ := strconv.Atoi(seasons[j])
				return a < b
			})
			var videos []map[string]any
			for _, s := range seasons {
				eps := info.Episodes[s]
				sort.Slice(eps, func(i, j int) bool {
					a, _ := strconv.Atoi(string(eps[i].EpisodeNum))
					b, _ := strconv.Atoi(string(eps[j].EpisodeNum))
					return a < b
				})
				for _, ep := range eps {
					sn, _ := strconv.Atoi(s)
					en, _ := strconv.Atoi(string(ep.EpisodeNum))
					title := ep.Title
					if title == "" {
						title = fmt.Sprintf("Episode %d", en)
					}
					videos = append(videos, map[string]any{
						"id":      "iptv:e:" + string(ep.ID) + ":" + ep.Ext,
						"title":   title,
						"season":  sn,
						"episode": en,
					})
				}
			}
			if len(videos) > 0 {
				m["videos"] = videos
			}
			return m, nil
		}
	}
	poster := e.Logo
	if r != nil {
		poster = imgProxyURL(r, e.Logo)
	}
	m := metaPreview(id, typ, name, poster, e.Desc, e.Group)
	if typ == "channel" {
		// Stremio's channel type plays its videos, so the channel itself is the single video.
		m["videos"] = []any{map[string]any{
			"id":       id,
			"title":    "Live",
			"released": time.Now().UTC().Format(time.RFC3339),
		}}
	}
	return m, nil
}

func streamObject(typ, id string) ([]map[string]any, error) {
	c := getCfg()
	parts := strings.Split(id, ":")
	// iptv : kind : rest...
	if len(parts) < 3 || parts[0] != "iptv" {
		return nil, nil
	}
	kind := parts[1]
	switch kind {
	case "l":
		sid := parts[2]
		return []map[string]any{
			{"name": "Auto", "title": "IPTV — HLS", "url": liveURL(sid)},
			{"name": "TS", "title": "IPTV — TS (لو الأول مش شغال)", "url": liveTSURL(sid)},
		}, nil
	case "m":
		if len(parts) < 3 {
			return nil, nil
		}
		ext := ""
		if len(parts) >= 4 {
			ext = parts[3]
		}
		return []map[string]any{{"name": "IPTV", "title": "IPTV", "url": vodURL(parts[2], ext)}}, nil
	case "e":
		ext := ""
		if len(parts) >= 4 {
			ext = parts[3]
		}
		return []map[string]any{{"name": "IPTV", "title": "IPTV", "url": epURL(parts[2], ext)}}, nil
	case "x":
		if c.Mode != "m3u" {
			return nil, nil
		}
		i, err := strconv.Atoi(parts[2])
		if err != nil {
			return nil, nil
		}
		entries, err := m3uPlaylist()
		if err != nil || i < 0 || i >= len(entries) {
			return nil, nil
		}
		return []map[string]any{{"name": "Auto", "title": "IPTV", "url": entries[i].URL}}, nil
	}
	return nil, nil
}

// ---------- http handlers ----------

type recentLog struct {
	mu    sync.Mutex
	items []string
}

var recent = &recentLog{}

// noteRequest records what Stremio asked for. The path only — never the query
// string, which can carry the refresh key.
func noteRequest(r *http.Request) {
	entry := time.Now().Format("15:04:05") + "  " + r.URL.Path
	if strings.Contains(r.URL.Path, "search=") {
		entry += "  [search]"
	}
	recent.mu.Lock()
	defer recent.mu.Unlock()
	recent.items = append(recent.items, entry)
	if len(recent.items) > 30 {
		recent.items = recent.items[len(recent.items)-30:]
	}
}

func cors(w http.ResponseWriter) {
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.Header().Set("Access-Control-Allow-Headers", "*")
	w.Header().Set("Access-Control-Allow-Methods", "GET, OPTIONS")
}

func writeJSON(w http.ResponseWriter, v any) {
	cors(w)
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	enc := json.NewEncoder(w)
	enc.Encode(v)
}

func splitExtra(extra string) (string, string, int) {
	genre, search, skip := "", "", 0
	if extra == "" {
		return genre, search, skip
	}
	vals, err := url.ParseQuery(extra)
	if err != nil {
		return genre, search, skip
	}
	genre = vals.Get("genre")
	search = vals.Get("search")
	if s := vals.Get("skip"); s != "" {
		if n, err := strconv.Atoi(s); err == nil {
			skip = n
		}
	}
	return genre, search, skip
}

func addonHandler(w http.ResponseWriter, r *http.Request) {
	if r.Method == "OPTIONS" {
		cors(w)
		return
	}
	p := strings.TrimPrefix(r.URL.Path, "/")
	noteRequest(r)

	if p == "manifest.json" {
		writeJSON(w, manifest())
		return
	}

	if !configured() {
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}

	if strings.HasPrefix(p, "catalog/") {
		rest := strings.TrimSuffix(strings.TrimPrefix(p, "catalog/"), ".json")
		parts := strings.SplitN(rest, "/", 3)
		if len(parts) < 2 {
			writeJSON(w, map[string]any{"metas": []any{}})
			return
		}
		typ, catID := parts[0], parts[1]
		extra := ""
		if len(parts) == 3 {
			extra = parts[2]
		}
		genre, search, skip := splitExtra(extra)
		metas, err := catalogMetas(r, typ, genre, search, skip)
		if err != nil {
			writeJSON(w, map[string]any{"metas": []any{}, "cacheMaxAge": 3600})
			return
		}
		if metas == nil {
			metas = []map[string]any{}
		}
		_ = catID
		writeJSON(w, map[string]any{"metas": metas, "cacheMaxAge": 3600})
		return
	}

	if strings.HasPrefix(p, "meta/") {
		rest := strings.TrimSuffix(strings.TrimPrefix(p, "meta/"), ".json")
		parts := strings.SplitN(rest, "/", 2)
		if len(parts) < 2 {
			http.NotFound(w, r)
			return
		}
		m, err := metaObject(r, parts[0], parts[1])
		if err != nil {
			writeJSON(w, map[string]any{"meta": nil})
			return
		}
		writeJSON(w, map[string]any{"meta": m})
		return
	}

	if strings.HasPrefix(p, "stream/") {
		rest := strings.TrimSuffix(strings.TrimPrefix(p, "stream/"), ".json")
		parts := strings.SplitN(rest, "/", 2)
		if len(parts) < 2 {
			writeJSON(w, map[string]any{"streams": []any{}})
			return
		}
		streams, err := streamObject(parts[0], parts[1])
		if err != nil || streams == nil {
			writeJSON(w, map[string]any{"streams": []any{}})
			return
		}
		writeJSON(w, map[string]any{"streams": streams})
		return
	}

	http.NotFound(w, r)
}

// ---------- setup / status UI ----------

var port = defaultPort

// expString renders exp_date whether the panel sends it as a number or a string.
func expString(v any) string {
	switch t := v.(type) {
	case float64:
		if t > 0 {
			return time.Unix(int64(t), 0).Format("2006-01-02")
		}
	case string:
		if n, err := strconv.ParseInt(strings.TrimSpace(t), 10, 64); err == nil && n > 0 {
			return time.Unix(n, 0).Format("2006-01-02")
		}
		if t != "" {
			return t
		}
	}
	return "—"
}

func mask(s string) string {
	if len(s) <= 2 {
		return strings.Repeat("*", len(s))
	}
	return s[:1] + strings.Repeat("*", len(s)-2) + s[len(s)-1:]
}

// indexStatus is the one-line progress of a kind's index.
func indexStatus(kind string) string {
	kiMu.Lock()
	li, ok := kiMem[kind]
	var cp kindIndex
	kiMu.Unlock()
	if ok {
		cp = *li.idx
	} else if !cacheGet("index:"+kind, 720*time.Hour, &cp) {
		return "لسه ما اتبنى"
	}
	if cp.Partial {
		return fmt.Sprintf("%d من %d قسم — بيكمل لوحده", len(cp.Done), cp.Total)
	}
	return fmt.Sprintf("كامل — %d عنصر", len(cp.Items))
}

func page(w http.ResponseWriter, body string) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	fmt.Fprintf(w, `<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>IPTV لـ Stremio</title>
<style>
:root{color-scheme:dark}
body{margin:0;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Tahoma,sans-serif;background:#0f1115;color:#e8eaed;line-height:1.7}
.wrap{max-width:640px;margin:0 auto;padding:28px 20px 60px}
h1{font-size:24px;margin:0 0 6px}
h2{font-size:17px;margin:26px 0 8px;color:#cfd3da}
p,li{color:#b9bec7;font-size:15px}
.card{background:#171a21;border:1px solid #242a35;border-radius:14px;padding:18px;margin:14px 0}
label{display:block;font-size:13px;color:#9aa2ae;margin:12px 0 6px}
input{width:100%%;box-sizing:border-box;padding:11px 12px;border-radius:10px;border:1px solid #2b323e;background:#0e1116;color:#e8eaed;font-size:15px;direction:ltr;text-align:left}
button{margin-top:16px;width:100%%;padding:13px;border-radius:10px;border:0;background:#2f6df6;color:#fff;font-size:16px;font-weight:600;cursor:pointer}
button.ghost{background:#232936;color:#cfd3da;font-weight:500;margin-top:8px}
a.btn{display:block;text-align:center;text-decoration:none;margin-top:10px;padding:12px;border-radius:10px;background:#1f9d55;color:#fff;font-weight:600}
code{background:#0e1116;border:1px solid #242a35;border-radius:8px;padding:2px 6px;direction:ltr;display:inline-block;font-size:13px;word-break:break-all}
.ok{color:#4ade80}.bad{color:#f87171}.muted{color:#7d8590;font-size:13px}
table{width:100%%;border-collapse:collapse;font-size:14px}td{padding:6px 0;border-bottom:1px solid #222833}
td:first-child{color:#9aa2ae}
</style></head><body><div class="wrap">%s</div></body></html>`, body)
}

func setupPage(w http.ResponseWriter, r *http.Request) {
	if !configured() {
		page(w, `<h1>IPTV لـ Stremio</h1>
<p>هتحتاج بيانات سيرفر IPTV بتاعك: العنوان واليوزر والباسورد. البيانات دي بتتحفظ على جهازك بس.</p>
<div class="card"><form method="post" action="/save">
<label>عنوان السيرفر (مثال: http://example.com:8080)</label>
<input name="server" placeholder="http://host:port" autocomplete="off" required>
<label>اسم المستخدم</label><input name="user" autocomplete="off" required>
<label>كلمة السر</label><input name="pass" type="password" autocomplete="off" required>
<button type="submit">تحقق واحفظ</button>
</form>
<p class="muted">لو سيرفرك بيدي رابط M3U بس، الصق الرابط كامل في خانة العنوان وسيب اليوزر والباسورد فاضيين.</p>
</div>`)
		return
	}

	c := getCfg()
	cooling, reason := gate.cooling()
	gate.mu.Lock()
	ui := gate.userInfo
	calls := gate.calls
	lastErr := gate.lastErr
	loginAt := gate.loginAt
	gate.mu.Unlock()

	exp := "—"
	maxConn := "—"
	status := "—"
	if ui != nil {
		if v, ok := ui["exp_date"]; ok && v != nil {
			exp = expString(v)
		}
		if v, ok := ui["max_connections"]; ok && v != nil {
			maxConn = fmt.Sprint(v)
		}
		if v, ok := ui["status"]; ok {
			status = fmt.Sprint(v)
		}
	}

	var sb strings.Builder
	sb.WriteString(`<h1>IPTV لـ Stremio</h1>`)
	if r.URL.Query().Get("keysaved") != "" {
		sb.WriteString(`<div class="card"><p class="ok">✔ المفتاح اتغير. الرابط الجديد تحت — حدّث الـBookmark والـShortcut.</p></div>`)
	}
	if r.URL.Query().Get("keyerror") != "" {
		sb.WriteString(`<div class="card"><p class="bad">المفتاح لازم يكون من ١٢ لـ٦٤ حرف، حروف إنجليزي أو أرقام أو - أو _ بس.</p></div>`)
	}
	if k := r.URL.Query().Get("refreshed"); k != "" {
		label := map[string]string{"live": "القنوات المباشرة", "movies": "الأفلام", "series": "المسلسلات", "all": "كل حاجة"}[k]
		if label == "" {
			label = k
		}
		fmt.Fprintf(&sb, `<div class="card"><p class="ok">✔ اتمسح كاش %s. اقفل Stremio (Cmd+Q) وافتحه تاني، وبعدها أول ما تفتح القسم هيقرأ من السيرفر من جديد.</p></div>`, label)
	}
	if r.URL.Query().Get("imgcleared") != "" {
		sb.WriteString(`<div class="card"><p class="ok">✔ اتمسح كاش الصور. مفيش حاجة اتأثرت — الصور هتتحمل تاني أول ما تفتح قسم.</p></div>`)
	}
	if cooling {
		fmt.Fprintf(&sb, `<div class="card"><p class="bad">متوقف مؤقتاً بعد خطأ من السيرفر: %s</p><p class="muted">مش هبعت أي طلب تاني لمدة %d دقيقة. ده اللي بيمنع البان.</p></div>`, html.EscapeString(reason), int(cooldown.Minutes()))
	}
	fmt.Fprintf(&sb, `<div class="card"><table>
<tr><td>الإصدار</td><td>%s</td></tr>
<tr><td>السيرفر</td><td>%s</td></tr>
<tr><td>المستخدم</td><td>%s</td></tr>
<tr><td>حالة الحساب</td><td>%s</td></tr>
<tr><td>ينتهي في</td><td>%s</td></tr>
<tr><td>أقصى أجهزة</td><td>%s</td></tr>
<tr><td>طلبات اتبعتت</td><td>%d</td></tr>
<tr><td>آخر تحقق</td><td>%s</td></tr>
</table>`, version, html.EscapeString(c.Server), html.EscapeString(mask(c.User)), html.EscapeString(status), exp, html.EscapeString(maxConn), calls, loginAt.Format("2006-01-02 15:04"))
	if lastErr != "" {
		fmt.Fprintf(&sb, `<p class="bad">آخر خطأ: %s</p>`, html.EscapeString(lastErr))
	}
	sb.WriteString(`</div>`)

	manifestURL := fmt.Sprintf("http://127.0.0.1:%d/manifest.json", port)
	sb.WriteString(`<div class="card"><h2>حالة الفهرس</h2><table>`)
	for _, kk := range [][2]string{{"live", "القنوات"}, {"vod", "الأفلام"}, {"series", "المسلسلات"}} {
		if getCfg().Mode == "m3u" && kk[0] != "live" {
			continue
		}
		fmt.Fprintf(&sb, `<tr><td>%s</td><td>%s</td></tr>`, kk[1], html.EscapeString(indexStatus(kk[0])))
	}
	sb.WriteString(`</table><p class="muted">لو مكتوب "بيكمل لوحده"، البرنامج بيكمل باقي الأقسام على دفعات صغيرة وبيقف بين كل قسم والتاني، عشان السيرفر مايزعلش.</p></div>`)

	// image cache
	imgBytes, imgCount := imgCacheStats()
	sb.WriteString(`<div class="card"><h2>كاش الصور (البوسترات واللوجوهات)</h2>`)
	fmt.Fprintf(&sb, `<p>المساحة المستخدمة: <strong>%s</strong> من %s — %d صورة</p>`, humanBytes(imgBytes), humanBytes(imgCacheCap), imgCount)
	sb.WriteString(`<p class="muted">كل صورة بتتحمل من السيرفر مرة واحدة بس وبعدها بتتقدم من هنا، عشان الأقسام تفتح بسرعة والسيرفر مايزعلش. لما الكاش يوصل الحد، أقدم الصور بتتمسح لوحدها.</p>
<form method="post" action="/imgclear"><button class="ghost" type="submit">امسح كاش الصور</button></form>
<p class="muted">المسح آمن تماماً: الصور هتتحمل تاني أول ما تفتح أي قسم.</p></div>`)

	fmt.Fprintf(&sb, `<div class="card"><h2>التركيب في Stremio</h2>
<p>افتح Stremio، وبعدين دوس على الزرار ده:</p>
<a class="btn" href="stremio://127.0.0.1:%d/manifest.json">أضف الـAddon لـStremio</a>
<p class="muted">أو الصق الرابط ده في Addons → Install from URL:</p>
<p><code>%s</code></p>
<p class="muted">بعد التركيب هتلاقي صفوف IPTV Live و IPTV Movies و IPTV Series في Discover، والقنوات كمان في Live TV.</p>
</div>`, port, manifestURL)

	sb.WriteString(`<div class="card"><h2>تحديث المحتوى</h2>
<p>لو نزلت قنوات أو أفلام أو مسلسلات جديدة على السيرفر، اضغط الزرار اللي يخصها. مش بيتبعت أي طلب للسيرفر دلوقتي — أول ما تفتح القسم هيقراه من جديد.</p>`)
	if c.Mode == "m3u" {
		sb.WriteString(`<form method="post" action="/refresh?k=live"><button class="ghost" type="submit">تحديث القنوات</button></form>`)
	} else {
		sb.WriteString(`<form method="post" action="/refresh?k=live"><button class="ghost" type="submit">تحديث القنوات المباشرة</button></form>
<form method="post" action="/refresh?k=movies"><button class="ghost" type="submit">تحديث الأفلام</button></form>
<form method="post" action="/refresh?k=series"><button class="ghost" type="submit">تحديث المسلسلات</button></form>`)
	}
	sb.WriteString(`<form method="post" action="/refresh?k=all"><button class="ghost" type="submit">تحديث كل حاجة</button></form>
<p class="muted">بعد أي تحديث: اقفل Stremio بـCmd+Q وافتحه تاني، عشان Stremio نفسه ينسى النسخة القديمة اللي عنده.</p>`)
	if key := getCfg().Key; key != "" {
		running, _, rst, rfin, rres := refreshRun.snapshot()
		switch {
		case running:
			fmt.Fprintf(&sb, `<h2>آخر تحديث</h2><p class="ok">شغال دلوقتي — بدأ %s، والمحتوى القديم لسه شغال.</p>`, rst.Format("15:04"))
		case !rfin.IsZero():
			var parts []string
			for _, kk := range []string{"live", "vod", "series"} {
				if msg := rres[kk]; msg != "" {
					parts = append(parts, kindLabel(kk)+": "+msg)
				}
			}
			fmt.Fprintf(&sb, `<h2>آخر تحديث</h2><p>خلص %s — %s</p>`, rfin.Format("15:04"), html.EscapeString(strings.Join(parts, " • ")))
		}
		fmt.Fprintf(&sb, `<h2>رابط تحديث سريع</h2>
<p>احفظ الرابط ده في Safari (Bookmarks) أو في Shortcut ودوس عليه وقت ما تحب — بيعمل تحديث كامل على طول، والصفحة بتقولك النتيجة.</p>
<p><code>http://127.0.0.1:%d/refresh?key=%s&amp;k=all</code></p>
<h2>المفتاح</h2>
<p>المفتاح بيفضل زي ما هو مع كل تحديث للبرنامج. لو عايز مفتاح تحفظه بسهولة، اكتب واحد من عندك هنا.</p>
<form method="post" action="/key">
<input name="key" value="%s" autocomplete="off" spellcheck="false">
<button type="submit">احفظ المفتاح</button>
</form>
<p class="muted">من ١٢ لـ٦٤ حرف: حروف إنجليزي أو أرقام أو - أو _. تغييره يوقف الروابط القديمة.</p>`, port, html.EscapeString(key), html.EscapeString(key))

		// local-network access for a Shortcut on the phone
		sb.WriteString(`<h2>الوصول من الموبايل (نفس الشبكة)</h2>`)
		if !c.LAN {
			sb.WriteString(`<p class="bad">مقفول. البرنامج بيسمع على 127.0.0.1 بس، فالموبايل مش هيوصله.</p>
<p>لو فتحته، أي جهاز على نفس الواي فاي هيقدر يبعت طلب التحديث لو معاه المفتاح. باقي الصفحة (البيانات، الإعدادات، المفتاح نفسه) هتفضل مقفولة على أي جهاز تاني — بس اللي جاي من الجهاز ده.</p>
<form method="post" action="/lan"><input type="hidden" name="on" value="1"><button type="submit">افتح الوصول من الشبكة</button></form>`)
		} else {
			sb.WriteString(`<p class="ok">مفتوح على الشبكة المحلية.</p>`)
			if ip := lanIP(); ip != "" {
				fmt.Fprintf(&sb, `<p>رابط التحديث من الموبايل (Shortcuts → Get Contents of URL):</p>
<p><code>http://%s:%d/refresh?key=%s&amp;k=all</code></p>
<p>رابط الـAddon لـStremio على الموبايل (Addons → Install from URL):</p>
<p><code>http://%s:%d/t/%s/manifest.json</code></p>
<p>ورابط قائمة M3U لأي مشغل تاني على الموبايل:</p>
<p><code>http://%s:%d/t/%s/playlist.m3u</code></p>
<p class="muted">لو الـIP اتغير (بعد إعادة تشغيل الراوتر مثلاً)، افتح الصفحة دي من الماك وخد الروابط الجديدة.</p>`, ip, port, html.EscapeString(key), ip, port, html.EscapeString(key), ip, port, html.EscapeString(key))
			} else {
				sb.WriteString(`<p class="bad">مش لاقي عنوان الشبكة. اتأكد إن الماك على الواي فاي.</p>`)
			}
			sb.WriteString(`<p class="bad">تحذير: اللي معاه الرابط اللي فيه المفتاح يقدر يشغّل التحديث، ويقدر كمان يتفرج على قنواتك من Stremio — لأن Stremio ماعندوش تسجيل دخول. غيّر المفتاح لو حسيت إنه اتكشف.</p>
<form method="post" action="/lan"><input type="hidden" name="on" value="0"><button class="ghost" type="submit">اقفل الوصول من الشبكة</button></form>
<p class="muted">أول مرة بعد التفعيل، الماك ممكن يسأل: "Do you want the application iptv-addon to accept incoming network connections?" — اختار Allow. لو مقفول، افتح System Settings → Network → Firewall → Options واسمح لـ iptv-addon.</p>`)
		}
	}
	sb.WriteString(`</div>`)

	sb.WriteString(`<div class="card"><form method="post" action="/test"><button class="ghost" type="submit">اختبر الاتصال بطلب واحد</button></form>
<form method="post" action="/reset"><button class="ghost" type="submit">تغيير البيانات</button></form>
<p class="muted">سيب البرنامج شغال طول ما أنت بتستخدم Stremio. اقفل النافذة السودة لما تخلص.</p></div>`)
	page(w, sb.String())
}

func handleSave(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}
	r.ParseForm()
	server := strings.TrimSpace(r.FormValue("server"))
	user := strings.TrimSpace(r.FormValue("user"))
	pass := r.FormValue("pass")

	c := Config{}
	if strings.HasPrefix(server, "http://") || strings.HasPrefix(server, "https://") {
		if strings.Contains(strings.ToLower(server), ".m3u") || strings.Contains(strings.ToLower(server), "get.php") {
			if user == "" || pass == "" {
				c = Config{Mode: "m3u", Playlist: server}
			}
		}
	}
	if c.Mode == "" {
		c = Config{Mode: "xtream", Server: server, User: user, Pass: pass}
	}
	// a fresh config invalidates the cooldown from an earlier mistake
	gate.mu.Lock()
	gate.coolUntil = time.Time{}
	gate.coolReason = ""
	gate.mu.Unlock()

	if err := saveConfig(c); err != nil {
		page(w, `<h1>مشكلة</h1><p class="bad">مش قادر أحفظ البيانات: `+html.EscapeString(err.Error())+`</p><p><a href="/">رجوع</a></p>`)
		return
	}

	if c.Mode == "xtream" {
		info, err := loginInfo()
		if err != nil {
			page(w, `<h1>الاتصال فشل</h1><p class="bad">`+html.EscapeString(err.Error())+`</p>
<p>اتأكد من العنوان واليوزر والباسورد وجرب تاني.</p>
<form method="post" action="/reset"><button type="submit">تغيير البيانات</button></form>`)
			return
		}
		msg := `<h1>تمام، البيانات شغالة</h1><div class="card"><table>`
		for _, k := range []string{"status", "exp_date", "max_connections", "active_cons"} {
			if v, ok := info[k]; ok {
				val := fmt.Sprint(v)
				if k == "exp_date" {
					val = expString(v)
				}
				msg += fmt.Sprintf(`<tr><td>%s</td><td>%s</td></tr>`, k, html.EscapeString(val))
			}
		}
		msg += `</table><p class="muted">دي كانت أول وآخر طلب لحد ما تفتح حاجة في Stremio.</p></div>
<form method="post" action="/warm"><button type="submit">هيّئ قوايم الأقسام (٣ طلبات صغيرة)</button></form>
<p><a class="btn" href="/">كمّل للتركيب</a></p>`
		page(w, msg)
		return
	}
	http.Redirect(w, r, "/", http.StatusFound)
}

func handleWarm(w http.ResponseWriter, r *http.Request) {
	// three small, serialised requests — categories only
	kinds := []string{"live", "vod", "series"}
	if k := r.URL.Query().Get("k"); k != "" {
		kinds = []string{k}
	}
	for _, k := range kinds {
		categories(k)
		if cooling, _ := gate.cooling(); cooling {
			break
		}
	}
	http.Redirect(w, r, "/", http.StatusFound)
}

// handleCats is a diagnostics endpoint: one small upstream call, category names only.
func handleCats(w http.ResponseWriter, r *http.Request) {
	k := r.URL.Query().Get("k")
	if k == "" {
		k = "live"
	}
	cats, err := categories(k)
	if err != nil {
		writeJSON(w, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	names := make([]string, 0, len(cats))
	for _, c := range cats {
		names = append(names, c.Name)
	}
	writeJSON(w, map[string]any{"ok": true, "kind": k, "count": len(cats), "names": names})
}

func handleTest(w http.ResponseWriter, r *http.Request) {
	info, err := loginInfo()
	if err != nil {
		page(w, `<h1>الاختبار فشل</h1><p class="bad">`+html.EscapeString(err.Error())+`</p><p><a href="/">رجوع</a></p>`)
		return
	}
	page(w, `<h1>الاتصال تمام</h1><p class="ok">السيرفر رد على طلب واحد بنجاح.</p>
<div class="card"><p>حالة الحساب: `+html.EscapeString(fmt.Sprint(info["status"]))+`</p></div><p><a href="/">رجوع</a></p>`)
}

func prefixesFor(k string) []string {
	switch k {
	case "live":
		return []string{"cats:live", "live:", "index:live", "nocat:live", "m3u:"}
	case "movies":
		return []string{"cats:vod", "vod:", "index:vod", "nocat:vod"}
	case "series":
		return []string{"cats:series", "ser:", "index:series", "nocat:series"}
	}
	return []string{""}
}

func kindsFor(k string) []string {
	switch k {
	case "live":
		return []string{"live"}
	case "movies":
		return []string{"vod"}
	case "series":
		return []string{"series"}
	case "all":
		if getCfg().Mode == "m3u" {
			return []string{"live"}
		}
		return []string{"live", "vod", "series"}
	}
	return nil
}

// rebuildKind fetches a kind again and swaps it in. On failure the previous
// index keeps serving.
func rebuildKind(kind string) error {
	ki, err := buildKindIndex(kind)
	if err != nil {
		return err
	}
	li := makeLoaded(ki)
	kiMu.Lock()
	kiMem[kind] = li
	kiMu.Unlock()
	return nil
}

// refreshKinds drops the cache for each kind and fetches it again, one request
// at a time, stopping at the first real failure.
func refreshKinds(kinds []string) map[string]string {
	out := map[string]string{}
	if configured() && getCfg().Mode != "m3u" {
		loginInfo()
	}
	for _, k := range kinds {
		// only the category list is dropped up front; the old index stays until
		// the new one is in hand, so a failure keeps the previous data serving
		if getCfg().Mode == "m3u" {
			clearCache([]string{"m3u:"})
		} else {
			// re-probe the whole-account capability once per refresh
			clearCache([]string{"cats:" + k, "nocat:" + k})
		}
		if cooling, reason := gate.cooling(); cooling {
			out[k] = "متوقف مؤقتاً بعد خطأ: " + reason
			break
		}
		if err := rebuildKind(k); err != nil {
			out[k] = "فشل: " + err.Error()
			continue
		}
		kiMu.Lock()
		n := 0
		if li, ok := kiMem[k]; ok {
			n = len(li.idx.Items)
		}
		kiMu.Unlock()
		out[k] = fmt.Sprintf("تم (%d عنصر)", n)
	}
	return out
}

type refreshState struct {
	mu       sync.Mutex
	running  bool
	kind     string
	started  time.Time
	finished time.Time
	results  map[string]string
}

var refreshRun = &refreshState{}

func (rs *refreshState) snapshot() (bool, string, time.Time, time.Time, map[string]string) {
	rs.mu.Lock()
	defer rs.mu.Unlock()
	res := map[string]string{}
	for k, v := range rs.results {
		res[k] = v
	}
	return rs.running, rs.kind, rs.started, rs.finished, res
}

// startRefresh kicks a refresh off in the background and returns at once. A
// second request while one is running does nothing.
func startRefresh(k string, kinds []string) bool {
	refreshRun.mu.Lock()
	if refreshRun.running {
		refreshRun.mu.Unlock()
		return false
	}
	refreshRun.running = true
	refreshRun.kind = k
	refreshRun.started = time.Now()
	refreshRun.finished = time.Time{}
	refreshRun.results = map[string]string{}
	refreshRun.mu.Unlock()

	logLine("[refresh] started k=%s kinds=%v", k, kinds)
	go func() {
		res := refreshKinds(kinds)
		refreshRun.mu.Lock()
		refreshRun.results = res
		refreshRun.running = false
		refreshRun.finished = time.Now()
		refreshRun.mu.Unlock()
		logLine("[refresh] finished k=%s results=%v", k, res)
	}()
	return true
}

func kindLabel(kind string) string {
	return map[string]string{"live": "القنوات", "vod": "الأفلام", "series": "المسلسلات"}[kind]
}

// renderRefresh answers the bookmark URL immediately with the current state.
func renderRefresh(w http.ResponseWriter, k string, kinds []string, started bool) {
	running, _, st, fin, res := refreshRun.snapshot()

	var sb strings.Builder
	if running {
		fmt.Fprintf(&sb, `<h1>التحديث شغال دلوقتي</h1><div class="card"><p>بدأ الساعة %s. المحتوى القديم لسه شغال لحد ما يخلص.</p>`, st.Format("15:04:05"))
		if started {
			sb.WriteString(`<p class="ok">✔ بدأ التحديث في الخلفية — ممكن تقفل الصفحة أو تسيبها مفتوحة.</p>`)
		}
		sb.WriteString(`<p class="muted">الصفحة بتتحدث لوحدها كل ٥ ثواني.</p></div>`)
		sb.WriteString(`<p><a href="/">صفحة البرنامج</a></p>`)
		// auto-refresh while it runs
		fmt.Fprintf(w, `<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta http-equiv="refresh" content="5"><title>التحديث</title></head><body>%s</body></html>`, wrapStyle(sb.String()))
		return
	}

	if !fin.IsZero() {
		fmt.Fprintf(&sb, `<h1>آخر تحديث: %s</h1><div class="card"><table>`, fin.Format("15:04:05"))
		for _, kind := range kinds {
			msg := res[kind]
			if msg == "" {
				continue
			}
			cls := "ok"
			if strings.HasPrefix(msg, "فشل") || strings.HasPrefix(msg, "متوقف") {
				cls = "bad"
			}
			fmt.Fprintf(&sb, `<tr><td>%s</td><td class="%s">%s</td></tr>`, kindLabel(kind), cls, html.EscapeString(msg))
		}
		sb.WriteString(`</table><p class="muted">لو حاجة فشلت، النسخة القديمة لسه شغالة زي ما هي.</p></div><p><a href="/">صفحة البرنامج</a></p>`)
		page(w, sb.String())
		return
	}

	sb.WriteString(`<h1>ما فيش تحديث اتعمل لسه</h1><p><a href="/">صفحة البرنامج</a></p>`)
	page(w, sb.String())
}

// wrapStyle gives the auto-refreshing page the same look as the rest.
func wrapStyle(body string) string {
	return `<style>body{font-family:-apple-system,Tahoma,sans-serif;background:#0f1115;color:#e8eaed;padding:28px;line-height:1.8}
a{color:#7aa2ff}.card{background:#171a21;border:1px solid #242a35;border-radius:14px;padding:18px}
.ok{color:#4ade80}.bad{color:#f87171}.muted{color:#7d8590;font-size:13px}</style>` + body
}

// handleRefresh clears cached content for one kind (or everything) without
// touching the panel. The next catalog open does the one request.
func handleRefresh(w http.ResponseWriter, r *http.Request) {
	k := r.URL.Query().Get("k")
	if k == "" {
		k = "all"
	}
	kinds := kindsFor(k)

	if r.Method == "GET" {
		key := r.URL.Query().Get("key")
		if kinds == nil {
			http.NotFound(w, r)
			return
		}
		if key == "" || key != getCfg().Key {
			logLine("[refresh] rejected: key did not match (given length %d, expected length %d)", len(key), len(getCfg().Key))
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			w.WriteHeader(http.StatusForbidden)
			fmt.Fprint(w, `<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><title>المفتاح مش مطابق</title>
<style>body{font-family:-apple-system,Tahoma,sans-serif;background:#0f1115;color:#e8eaed;padding:40px;line-height:1.8}
a{color:#7aa2ff}</style></head><body>
<h1>المفتاح مش مطابق</h1>
<p>الرابط اللي فتحته فيه مفتاح قديم. المفتاح الحالي موجود في صفحة البرنامج.</p>
<p><a href="/">افتح صفحة البرنامج وخد الرابط الجديد</a></p>
</body></html>`)
			return
		}
		started := startRefresh(k, kinds)
		renderRefresh(w, k, kinds, started)
		return
	}

	if r.Method != "POST" {
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}
	if kinds == nil {
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}
	if k == "all" {
		resetIndex()
		resetKindIndex()
	} else {
		resetKindIndex(kinds[0])
	}
	clearCache(prefixesFor(k))
	http.Redirect(w, r, "/?refreshed="+url.QueryEscape(k), http.StatusFound)
}

// handleSetKey lets him choose his own refresh key, so a bookmark survives
// every update without copying a long random string again.
func handleSetKey(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}
	r.ParseForm()
	key := strings.TrimSpace(r.FormValue("key"))
	ok := len(key) >= 12 && len(key) <= 64
	for _, r2 := range key {
		if !(r2 >= 'a' && r2 <= 'z' || r2 >= 'A' && r2 <= 'Z' || r2 >= '0' && r2 <= '9' || r2 == '-' || r2 == '_') {
			ok = false
			break
		}
	}
	if !ok {
		http.Redirect(w, r, "/?keyerror=1", http.StatusFound)
		return
	}
	c := getCfg()
	c.Key = key
	if err := saveConfig(c); err != nil {
		http.Redirect(w, r, "/?keyerror=1", http.StatusFound)
		return
	}
	logLine("[refresh] key changed by the user (length %d)", len(key))
	http.Redirect(w, r, "/?keysaved=1", http.StatusFound)
}

// m3uQuote wraps a value in quotes and strips anything that would break the line.
func m3uQuote(s string) string {
	s = strings.ReplaceAll(s, `"`, "")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return `"` + strings.TrimSpace(s) + `"`
}

// emitPlaylistKind writes one kind (live or vod) in the panel's own category
// order, so a player that builds its groups in first-seen order shows the same
// order as the setup page and the Stremio catalogs. Categories the panel lists
// come first; anything left over (a category the panel no longer lists) goes at
// the end, alphabetically.
func emitPlaylistKind(sb *strings.Builder, kind string, urlFor func(indexItem) string, fallbackGroup string) {
	li, err := getKindIndex(kind)
	if err != nil {
		logLine("[playlist] kind=%s skipped: %v", kind, err)
		return
	}
	byCat := map[string][]indexItem{}
	for _, it := range li.idx.Items {
		byCat[it.Cat] = append(byCat[it.Cat], it)
	}

	var order []string
	if cats, err := categories(kind); err == nil {
		for _, c := range cats {
			order = append(order, c.Name)
		}
	}

	seen := map[string]bool{}
	emit := func(group string) {
		items := byCat[group]
		if len(items) == 0 {
			return
		}
		if group == "" {
			group = fallbackGroup
		}
		for _, it := range items {
			name := strings.TrimSpace(it.Name)
			if name == "" {
				continue
			}
			fmt.Fprintf(sb, "#EXTINF:-1 tvg-id=%s tvg-name=%s tvg-logo=%s group-title=%s,%s\n#EXTGRP:%s\n%s\n",
				m3uQuote(""), m3uQuote(name), m3uQuote(it.Logo), m3uQuote(group), name, group, urlFor(it))
		}
	}
	for _, name := range order {
		if seen[name] {
			continue
		}
		seen[name] = true
		emit(name)
	}
	var rest []string
	for name := range byCat {
		if !seen[name] {
			rest = append(rest, name)
		}
	}
	sort.Strings(rest)
	for _, name := range rest {
		emit(name)
	}
}

// ---------- image proxy ----------
// Posters and logos are fetched from the panel once, stored on disk and then
// served from here. Catalogs only ever carry the proxy URL, so a slow image can
// never hold up a catalog response.

var (
	imgSem      = make(chan struct{}, imgWorkers)
	hostMu      sync.Mutex
	hostCache   = map[string]bool{}
	hostCacheAt time.Time
)

// allowedImageHosts is the panel host plus every host that appears in an
// indexed logo. Anything else is refused, so the proxy cannot be used to reach
// arbitrary addresses.
func allowedImageHosts() map[string]bool {
	hostMu.Lock()
	defer hostMu.Unlock()
	if len(hostCache) > 0 && time.Since(hostCacheAt) < 10*time.Minute {
		return hostCache
	}
	out := map[string]bool{}
	if u, err := url.Parse(serverBase()); err == nil {
		out[strings.ToLower(u.Hostname())] = true
	}
	add := func(logo string) {
		if u, err := url.Parse(logo); err == nil && u.Hostname() != "" {
			out[strings.ToLower(u.Hostname())] = true
		}
	}
	for _, kind := range []string{"live", "vod", "series"} {
		var ki kindIndex
		kiMu.Lock()
		li, ok := kiMem[kind]
		kiMu.Unlock()
		if ok {
			for _, it := range li.idx.Items {
				add(it.Logo)
			}
			continue
		}
		if cacheGet("index:"+kind, 720*time.Hour, &ki) {
			for _, it := range ki.Items {
				add(it.Logo)
			}
		}
	}
	hostCache = out
	hostCacheAt = time.Now()
	return out
}

func imgPath(src string) string {
	sum := sha1.Sum([]byte(src))
	return filepath.Join(dataDir, "img", hex.EncodeToString(sum[:]))
}

func handleImg(w http.ResponseWriter, r *http.Request) {
	enc := strings.TrimPrefix(r.URL.Path, "/img/")
	raw, err := base64.RawURLEncoding.DecodeString(enc)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	src := string(raw)
	u, err := url.Parse(src)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || !allowedImageHosts()[strings.ToLower(u.Hostname())] {
		http.NotFound(w, r)
		return
	}
	path := imgPath(src)
	if b, err := os.ReadFile(path); err == nil && len(b) > 0 {
		os.Chtimes(path, time.Now(), time.Now()) // keep it warm for eviction
		w.Header().Set("Content-Type", http.DetectContentType(b))
		w.Header().Set("Cache-Control", "public, max-age=604800")
		w.Write(b)
		return
	}
	imgSem <- struct{}{}
	defer func() { <-imgSem }()
	cl := &http.Client{Timeout: 15 * time.Second}
	req, err := http.NewRequest("GET", src, nil)
	if err != nil {
		imgFallback(w, r, src)
		return
	}
	req.Header.Set("User-Agent", "StremioIPTV/"+version)
	resp, err := cl.Do(req)
	if err != nil {
		imgFallback(w, r, src)
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		imgFallback(w, r, src)
		return
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, imgMaxBytes))
	if err != nil || len(b) == 0 {
		imgFallback(w, r, src)
		return
	}
	os.MkdirAll(filepath.Join(dataDir, "img"), 0o755)
	if tmp := path + ".tmp"; os.WriteFile(tmp, b, 0o644) == nil {
		os.Rename(tmp, path)
	}
	go evictImages()
	w.Header().Set("Content-Type", http.DetectContentType(b))
	w.Header().Set("Cache-Control", "public, max-age=604800")
	w.Write(b)
}

// imgFallback sends the player straight to the panel when this addon cannot get
// the image itself. A redirect beats a broken tile: the poster still shows if the
// panel is reachable from the device, and nothing is cached so the next try is real.
func imgFallback(w http.ResponseWriter, r *http.Request, src string) {
	w.Header().Set("Cache-Control", "no-store")
	http.Redirect(w, r, src, http.StatusFound)
}

// imgCacheStats reports how much space the image cache is using right now.
func imgCacheStats() (int64, int) {
	entries, err := os.ReadDir(filepath.Join(dataDir, "img"))
	if err != nil {
		return 0, 0
	}
	var total int64
	var n int
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		total += info.Size()
		n++
	}
	return total, n
}

// clearImgCache deletes every cached image. Nothing else depends on these files,
// so the only effect is that the next poster is fetched again from the panel.
func clearImgCache() (int, error) {
	dir := filepath.Join(dataDir, "img")
	entries, err := os.ReadDir(dir)
	if err != nil {
		if os.IsNotExist(err) {
			return 0, nil
		}
		return 0, err
	}
	var n int
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		if os.Remove(filepath.Join(dir, e.Name())) == nil {
			n++
		}
	}
	return n, nil
}

func humanBytes(b int64) string {
	switch {
	case b >= 1<<30:
		return fmt.Sprintf("%.1f GB", float64(b)/float64(1<<30))
	case b >= 1<<20:
		return fmt.Sprintf("%d MB", b>>20)
	case b >= 1<<10:
		return fmt.Sprintf("%d KB", b>>10)
	}
	return fmt.Sprintf("%d B", b)
}

// evictImages keeps the image cache under its cap, oldest first.
func evictImages() {
	dir := filepath.Join(dataDir, "img")
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	type fi struct {
		path string
		size int64
		mod  time.Time
	}
	var files []fi
	var total int64
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		files = append(files, fi{filepath.Join(dir, e.Name()), info.Size(), info.ModTime()})
		total += info.Size()
	}
	if total <= imgCacheCap {
		return
	}
	sort.Slice(files, func(i, j int) bool { return files[i].mod.Before(files[j].mod) })
	for _, f := range files {
		if total <= imgCacheCap {
			break
		}
		if os.Remove(f.path) == nil {
			total -= f.size
		}
	}
}

// handleImgClear empties the image cache from the setup page.
func handleImgClear(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}
	clearImgCache()
	http.Redirect(w, r, "/?imgcleared=1", http.StatusFound)
}

// imgProxyURL turns a panel image URL into one served by this addon, keeping
// whatever path prefix the request arrived under.
func imgProxyURL(r *http.Request, src string) string {
	src = strings.TrimSpace(src)
	if src == "" {
		return ""
	}
	u, err := url.Parse(src)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") {
		return ""
	}
	scheme := "http"
	if r.TLS != nil || strings.EqualFold(r.Header.Get("X-Forwarded-Proto"), "https") {
		scheme = "https"
	}
	prefix := r.Header.Get("X-Addon-Prefix")
	return scheme + "://" + r.Host + prefix + "/img/" + base64.RawURLEncoding.EncodeToString([]byte(src))
}

// handlePlaylist serves the whole account as a plain M3U playlist, for players
// that only take a playlist URL: live channels first, then movies, each in the
// panel's category order. Series are left out on purpose — each series is dozens
// of episodes and a flat list of them is useless in a simple player.
func handlePlaylist(w http.ResponseWriter, r *http.Request) {
	if !configured() {
		http.Error(w, "not configured yet", http.StatusServiceUnavailable)
		return
	}
	var sb strings.Builder
	sb.WriteString("#EXTM3U\n")

	emitPlaylistKind(&sb, "live", func(it indexItem) string { return liveURL(it.ID) }, "Live")

	if getCfg().Mode != "m3u" {
		emitPlaylistKind(&sb, "vod", func(it indexItem) string { return vodURL(it.ID, it.Ext) }, "Movies")
	}

	logLine("[playlist] served, %d bytes", sb.Len())
	w.Header().Set("Content-Type", "audio/x-mpegurl; charset=utf-8")
	w.Header().Set("Content-Disposition", `attachment; filename="playlist.m3u"`)
	io.WriteString(w, sb.String())
}

// handleLAN turns local-network access on or off. It needs a restart to bind.
func handleLAN(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}
	r.ParseForm()
	on := r.FormValue("on") == "1"
	c := getCfg()
	changed := c.LAN != on
	c.LAN = on
	if err := saveConfig(c); err != nil {
		http.Redirect(w, r, "/?lanerror=1", http.StatusFound)
		return
	}
	if changed {
		logLine("[lan] set to %v, restart needed", on)
		page(w, `<h1>اتحفظ</h1><div class="card"><p>لازم البرنامج يعيد التشغيل عشان الإعداد الجديد يشتغل.</p>
<form method="post" action="/restart"><button type="submit">أعد تشغيل البرنامج</button></form>
<p class="muted">لو البرنامج مش مثبت كخدمة، اقفله وشغّله تاني بنفسك.</p></div><p><a href="/">رجوع</a></p>`)
		return
	}
	http.Redirect(w, r, "/", http.StatusFound)
}

func handleRestart(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}
	logLine("[app] restart requested from the page")
	page(w, `<h1>بيعيد التشغيل…</h1><p>استنى ثانيتين وافتح الصفحة تاني.</p>`)
	go func() {
		time.Sleep(700 * time.Millisecond)
		os.Exit(0)
	}()
}

func handleReset(w http.ResponseWriter, r *http.Request) {
	cfgMu.Lock()
	lastKey = cfg.Key
	cfgMu.Unlock()
	os.Remove(cfgPath)
	cfgMu.Lock()
	cfg = Config{}
	cfgMu.Unlock()
	http.Redirect(w, r, "/", http.StatusFound)
}

func handleStatus(w http.ResponseWriter, r *http.Request) {
	gate.mu.Lock()
	defer gate.mu.Unlock()
	cooling := time.Now().Before(gate.coolUntil)
	writeJSON(w, map[string]any{
		"version":     version,
		"configured":  configured(),
		"mode":        getCfg().Mode,
		"calls":       gate.calls,
		"last_call":   gate.lastCallAt.Format(time.RFC3339),
		"last_action": gate.lastAction,
		"last_error":  gate.lastErr,
		"cooling":     cooling,
		"cool_until":  gate.coolUntil.Format(time.RFC3339),
		"cool_reason": gate.coolReason,
		"recent":      append([]string{}, recent.items...),
		"refresh_running": func() bool {
			r, _, _, _, _ := refreshRun.snapshot()
			return r
		}(),
		"refresh_started": func() string {
			_, _, st, _, _ := refreshRun.snapshot()
			if st.IsZero() {
				return ""
			}
			return st.Format(time.RFC3339)
		}(),
		"refresh_results": func() map[string]string {
			_, _, _, _, res := refreshRun.snapshot()
			return res
		}(),
		"refresh_finished": func() string {
			_, _, _, fin, _ := refreshRun.snapshot()
			if fin.IsZero() {
				return ""
			}
			return fin.Format(time.RFC3339)
		}(),
	})
}

// ---------- main ----------

func openBrowser(u string) {
	switch runtime.GOOS {
	case "darwin":
		exec.Command("open", u).Start()
	case "windows":
		exec.Command("rundll32", "url.dll,FileProtocolHandler", u).Start()
	default:
		exec.Command("xdg-open", u).Start()
	}
}

func main() {
	d, err := os.UserConfigDir()
	if err != nil || d == "" {
		d = "."
	}
	dataDir = filepath.Join(d, "StremioIPTV")
	os.MkdirAll(filepath.Join(dataDir, "cache"), 0o755)
	cfgPath = filepath.Join(dataDir, "config.json")
	loadConfig()

	if p := os.Getenv("IPTV_PORT"); p != "" {
		if n, err := strconv.Atoi(p); err == nil {
			port = n
		}
	}

	fixedPort := os.Getenv("IPTV_PORT") != ""
	for i := 0; ; i++ {
		ln, err := net.Listen("tcp", fmt.Sprintf("%s:%d", bindAddr(), port))
		if err == nil {
			ln.Close()
			break
		}
		if fixedPort {
			// the addon URL in Stremio points at this exact port: wait for it, never move
			if i == 0 {
				fmt.Printf("المنفذ %d مشغول، بستنى يتفضى…\n", port)
			}
			if i >= 15 {
				fmt.Printf("المنفذ %d لسه مشغول بعد 30 ثانية. في نسخة تانية شغالة؟\n", port)
				os.Exit(1)
			}
			time.Sleep(2 * time.Second)
			continue
		}
		if i == 0 {
			fmt.Printf("المنفذ %d مشغول، بجرب غيره…\n", port)
		}
		port++
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/", setupPage)
	mux.HandleFunc("/save", handleSave)
	mux.HandleFunc("/test", handleTest)
	mux.HandleFunc("/warm", handleWarm)
	mux.HandleFunc("/cats", handleCats)
	mux.HandleFunc("/reset", handleReset)
	mux.HandleFunc("/refresh", handleRefresh)
	mux.HandleFunc("/key", handleSetKey)
	mux.HandleFunc("/lan", handleLAN)
	mux.HandleFunc("/playlist.m3u", handlePlaylist)
	mux.HandleFunc("/img/", handleImg)
	mux.HandleFunc("/imgclear", handleImgClear)
	mux.HandleFunc("/restart", handleRestart)
	mux.HandleFunc("/status.json", handleStatus)
	mux.HandleFunc("/manifest.json", addonHandler)
	mux.HandleFunc("/catalog/", addonHandler)
	mux.HandleFunc("/meta/", addonHandler)
	mux.HandleFunc("/stream/", addonHandler)

	u := fmt.Sprintf("http://127.0.0.1:%d/", port)
	fmt.Printf("\nIPTV addon for Stremio v%s\n", version)
	fmt.Printf("الصفحة: %s\n", u)
	fmt.Printf("Manifest: %smanifest.json\n", u)
	fmt.Printf("البيانات محفوظة في: %s\n", dataDir)
	if getCfg().LAN {
		fmt.Printf("LAN mode is on — listening on 0.0.0.0:%d, LAN address %s\n", port, lanIP())
	} else {
		fmt.Printf("listening on 127.0.0.1:%d (LAN mode off)\n", port)
	}
	fmt.Printf("\n")
	fmt.Printf("سيب النافذة دي مفتوحة. اقفلها لما تخلص.\n\n")

	if !configured() && os.Getenv("IPTV_NO_OPEN") == "" {
		go func() { time.Sleep(300 * time.Millisecond); openBrowser(u) }()
	}

	ensureKey()
	loadAccount()
	if configured() {
		// one login probe at startup so the page shows the account without a click
		go func() { loginInfo() }()
	}
	go func() {
		// every 24 hours, refresh the kinds that are already in use, in the
		// background, one request at a time
		for {
			time.Sleep(autoSync)
			kiMu.Lock()
			kinds := make([]string, 0, len(kiMem))
			for k := range kiMem {
				kinds = append(kinds, k)
			}
			kiMu.Unlock()
			for _, k := range kinds {
				if cooling, _ := gate.cooling(); cooling {
					break
				}
				rebuildKind(k)
			}
		}
	}()

	if err := http.ListenAndServe(fmt.Sprintf("%s:%d", bindAddr(), port), guard(mux)); err != nil {
		fmt.Printf("مشكلة في التشغيل: %v\n", err)
		os.Exit(1)
	}
}
