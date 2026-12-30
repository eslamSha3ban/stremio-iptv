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
	"crypto/sha1"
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
	version       = "1.2.0"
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
}

var (
	cfgMu   sync.RWMutex
	cfg     Config
	cfgPath string
	dataDir string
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
	}
}

func saveConfig(c Config) error {
	b, _ := json.MarshalIndent(c, "", "  ")
	if err := os.WriteFile(cfgPath, b, 0o600); err != nil {
		return err
	}
	cfgMu.Lock()
	cfg = c
	cfgMu.Unlock()
	return nil
}

func getCfg() Config {
	cfgMu.RLock()
	defer cfgMu.RUnlock()
	return cfg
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
	mu         sync.Mutex
	last       time.Time
	coolUntil  time.Time
	coolReason string
	calls      int
	lastErr    string
	lastCallAt time.Time
	lastAction string
	userInfo   map[string]any
	loginAt    time.Time
	loginErr   string
}

var gate = &Gate{}

func (g *Gate) cooling() (bool, string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if time.Now().Before(g.coolUntil) {
		return true, g.coolReason
	}
	return false, ""
}

func (g *Gate) trip(reason string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.coolUntil = time.Now().Add(cooldown)
	g.coolReason = reason
	g.lastErr = reason
}

func (g *Gate) fetch(rawurl, action string) ([]byte, error) {
	g.mu.Lock()
	if time.Now().Before(g.coolUntil) {
		r := g.coolReason
		g.mu.Unlock()
		return nil, fmt.Errorf("addon paused after an error from your server: %s", r)
	}
	if d := minGap - time.Since(g.last); d > 0 {
		time.Sleep(d)
	}
	g.last = time.Now()
	g.mu.Unlock()

	req, err := http.NewRequest("GET", rawurl, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "StremioIPTV/"+version)
	cl := &http.Client{Timeout: httpTimeout}
	resp, err := cl.Do(req)

	g.mu.Lock()
	g.calls++
	g.lastCallAt = time.Now()
	g.lastAction = action
	if err != nil {
		g.lastErr = err.Error()
	}
	g.mu.Unlock()

	if err != nil {
		g.trip("network error: " + err.Error())
		return nil, err
	}
	defer resp.Body.Close()
	body, rerr := io.ReadAll(io.LimitReader(resp.Body, maxBodyBytes))
	if rerr != nil {
		g.trip("read error: " + rerr.Error())
		return nil, rerr
	}
	if resp.StatusCode != 200 {
		reason := fmt.Sprintf("server answered HTTP %d", resp.StatusCode)
		if resp.StatusCode == 401 || resp.StatusCode == 403 {
			reason = "السيرفر رفض الطلب (HTTP " + strconv.Itoa(resp.StatusCode) + "). اتأكد من اليوزر والباسورد، ولو شغال على VPN جرّب من غيره"
		}
		if resp.StatusCode == 429 {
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
	Name    string `json:"name"`
	StreamID FlexID `json:"stream_id"`
	Icon    string `json:"stream_icon"`
	Rating  string `json:"rating"`
	Ext     string `json:"container_extension"`
	CatID   FlexID `json:"category_id"`
	Plot    string `json:"plot"`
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
		if g := genres(kind); len(g) > 0 {
			c["extra"] = []any{map[string]any{"name": "genre", "options": g}}
		} else {
			c["extra"] = []any{map[string]any{"name": "skip"}}
		}
		c["extraSupported"] = []string{"genre", "skip"}
		c["extraRequired"] = []string{}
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

// catalogMetas builds the item list for one catalog page.
func catalogMetas(typ, genre string, skip int) ([]map[string]any, error) {
	c := getCfg()

	if c.Mode == "m3u" {
		entries, err := m3uPlaylist()
		if err != nil {
			return nil, err
		}
		var out []map[string]any
		for i, e := range entries {
			if genre != "" && e.Group != genre {
				continue
			}
			id := "iptv:x:" + strconv.Itoa(i)
			idxPut(id, metaIndexEntry{Name: e.Name, Logo: e.Logo, Group: e.Group})
			out = append(out, metaPreview(id, "tv", e.Name, e.Logo, "", e.Group))
		}
		return paginate(out, skip), nil
	}

	kind := map[string]string{"tv": "live", "channel": "live", "movie": "vod", "series": "series"}[typ]
	cats, err := categories(kind)
	if err != nil {
		return nil, err
	}
	if len(cats) == 0 {
		return nil, nil
	}
	catID, catName := cats[0].ID, cats[0].Name
	if genre != "" {
		found := false
		for _, ct := range cats {
			if strings.EqualFold(ct.Name, genre) {
				catID, catName, found = ct.ID, ct.Name, true
				break
			}
		}
		if !found {
			return nil, nil
		}
	}

	var out []map[string]any
	switch kind {
	case "live":
		list, err := liveStreams(catID)
		if err != nil {
			return nil, err
		}
		for _, s := range list {
			id := "iptv:l:" + string(s.StreamID)
			idxPut(id, metaIndexEntry{Name: s.Name, Logo: s.Icon, Group: catName})
			out = append(out, metaPreview(id, "tv", s.Name, s.Icon, "", catName))
		}
	case "vod":
		list, err := vodStreams(catID)
		if err != nil {
			return nil, err
		}
		for _, s := range list {
			id := "iptv:m:" + string(s.StreamID) + ":" + s.Ext
			desc := s.Plot
			idxPut(id, metaIndexEntry{Name: s.Name, Logo: s.Icon, Desc: desc, Group: catName})
			out = append(out, metaPreview(id, "movie", s.Name, s.Icon, desc, catName))
		}
	case "series":
		list, err := seriesList(catID)
		if err != nil {
			return nil, err
		}
		for _, s := range list {
			id := "iptv:s:" + string(s.SeriesID)
			idxPut(id, metaIndexEntry{Name: s.Name, Logo: s.Cover, Desc: s.Plot, Group: catName})
			out = append(out, metaPreview(id, "series", s.Name, s.Cover, s.Plot, catName))
		}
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

func metaObject(typ, id string) (map[string]any, error) {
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
			m := metaPreview(id, "series", name, e.Logo, e.Desc, e.Group)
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
	m := metaPreview(id, typ, name, e.Logo, e.Desc, e.Group)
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

func splitExtra(extra string) (string, int) {
	genre, skip := "", 0
	if extra == "" {
		return genre, skip
	}
	vals, err := url.ParseQuery(extra)
	if err != nil {
		return genre, skip
	}
	genre = vals.Get("genre")
	if s := vals.Get("skip"); s != "" {
		if n, err := strconv.Atoi(s); err == nil {
			skip = n
		}
	}
	return genre, skip
}

func addonHandler(w http.ResponseWriter, r *http.Request) {
	if r.Method == "OPTIONS" {
		cors(w)
		return
	}
	p := strings.TrimPrefix(r.URL.Path, "/")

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
		genre, skip := splitExtra(extra)
		metas, err := catalogMetas(typ, genre, skip)
		if err != nil {
			writeJSON(w, map[string]any{"metas": []any{}})
			return
		}
		if metas == nil {
			metas = []map[string]any{}
		}
		_ = catID
		writeJSON(w, map[string]any{"metas": metas})
		return
	}

	if strings.HasPrefix(p, "meta/") {
		rest := strings.TrimSuffix(strings.TrimPrefix(p, "meta/"), ".json")
		parts := strings.SplitN(rest, "/", 2)
		if len(parts) < 2 {
			http.NotFound(w, r)
			return
		}
		m, err := metaObject(parts[0], parts[1])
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

func mask(s string) string {
	if len(s) <= 2 {
		return strings.Repeat("*", len(s))
	}
	return s[:1] + strings.Repeat("*", len(s)-2) + s[len(s)-1:]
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
			if n, ok := v.(float64); ok && n > 0 {
				exp = time.Unix(int64(n), 0).Format("2006-01-02")
			}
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
	if k := r.URL.Query().Get("refreshed"); k != "" {
		label := map[string]string{"live": "القنوات المباشرة", "movies": "الأفلام", "series": "المسلسلات", "all": "كل حاجة"}[k]
		if label == "" {
			label = k
		}
		fmt.Fprintf(&sb, `<div class="card"><p class="ok">✔ اتمسح كاش %s. اقفل Stremio (Cmd+Q) وافتحه تاني، وبعدها أول ما تفتح القسم هيقرأ من السيرفر من جديد.</p></div>`, label)
	}
	if cooling {
		fmt.Fprintf(&sb, `<div class="card"><p class="bad">متوقف مؤقتاً بعد خطأ من السيرفر: %s</p><p class="muted">مش هبعت أي طلب تاني لمدة %d دقيقة. ده اللي بيمنع البان.</p></div>`, html.EscapeString(reason), int(cooldown.Minutes()))
	}
	fmt.Fprintf(&sb, `<div class="card"><table>
<tr><td>السيرفر</td><td>%s</td></tr>
<tr><td>المستخدم</td><td>%s</td></tr>
<tr><td>حالة الحساب</td><td>%s</td></tr>
<tr><td>ينتهي في</td><td>%s</td></tr>
<tr><td>أقصى أجهزة</td><td>%s</td></tr>
<tr><td>طلبات اتبعتت</td><td>%d</td></tr>
<tr><td>آخر تحقق</td><td>%s</td></tr>
</table>`, html.EscapeString(c.Server), html.EscapeString(mask(c.User)), html.EscapeString(status), exp, html.EscapeString(maxConn), calls, loginAt.Format("2006-01-02 15:04"))
	if lastErr != "" {
		fmt.Fprintf(&sb, `<p class="bad">آخر خطأ: %s</p>`, html.EscapeString(lastErr))
	}
	sb.WriteString(`</div>`)

	manifestURL := fmt.Sprintf("http://127.0.0.1:%d/manifest.json", port)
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
<p class="muted">بعد أي تحديث: اقفل Stremio بـCmd+Q وافتحه تاني، عشان Stremio نفسه ينسى النسخة القديمة اللي عنده.</p></div>`)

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
					if n, ok := v.(float64); ok && n > 0 {
						val = time.Unix(int64(n), 0).Format("2006-01-02")
					}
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

// handleRefresh clears cached content for one kind (or everything) without
// touching the panel. The next catalog open does the one request.
func handleRefresh(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}
	k := r.URL.Query().Get("k")
	var prefixes []string
	switch k {
	case "live":
		prefixes = []string{"cats:live", "live:", "m3u:"}
	case "movies":
		prefixes = []string{"cats:vod", "vod:"}
	case "series":
		prefixes = []string{"cats:series", "ser:"}
	case "all":
		prefixes = []string{""}
		resetIndex()
	default:
		http.Redirect(w, r, "/", http.StatusFound)
		return
	}
	clearCache(prefixes)
	http.Redirect(w, r, "/?refreshed="+url.QueryEscape(k), http.StatusFound)
}

func handleReset(w http.ResponseWriter, r *http.Request) {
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
		ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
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
	mux.HandleFunc("/status.json", handleStatus)
	mux.HandleFunc("/manifest.json", addonHandler)
	mux.HandleFunc("/catalog/", addonHandler)
	mux.HandleFunc("/meta/", addonHandler)
	mux.HandleFunc("/stream/", addonHandler)

	u := fmt.Sprintf("http://127.0.0.1:%d/", port)
	fmt.Printf("\nIPTV addon for Stremio v%s\n", version)
	fmt.Printf("الصفحة: %s\n", u)
	fmt.Printf("Manifest: %smanifest.json\n", u)
	fmt.Printf("البيانات محفوظة في: %s\n\n", dataDir)
	fmt.Printf("سيب النافذة دي مفتوحة. اقفلها لما تخلص.\n\n")

	if !configured() && os.Getenv("IPTV_NO_OPEN") == "" {
		go func() { time.Sleep(300 * time.Millisecond); openBrowser(u) }()
	}

	if err := http.ListenAndServe(fmt.Sprintf("127.0.0.1:%d", port), mux); err != nil {
		fmt.Printf("مشكلة في التشغيل: %v\n", err)
		os.Exit(1)
	}
}
