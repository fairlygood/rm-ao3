// AO3 browser for reMarkable — AppLoad backend.
//
// Speaks AppLoad's backend protocol (SOCK_SEQPACKET, {int32 type, int32 length}
// header packet then contents packet), scrapes Archive of Our Own's HTML
// listings and, on request, saves a work into the reMarkable library:
//
//   browse: GET /works/search or /tags/<tag>/works  (filters + page)
//   save:   download /downloads/<id>/work.html, build a small EPUB,
//           then ask the xovi-message-broker to import it via rm-librarian
//           (ensureFolder <library folder>, importDocument <path>,<folder uuid>)
//           — no xochitl restart. The destination folder is a user setting
//           (settings.json), default "AO3"; "/" makes nested folders.
//
// AO3 notes: the bot wall wants browser-ish headers; the adult-content gate is
// passed with ?view_adult=true (the cookie jar keeps the page's view_adult
// cookie); rate limits are aggressive, so listing pages are cached in memory.
//
// State:    ~/.config/ao3-rm/state.json     {"tag_href","tag_name","rating","complete","sort","show_mature",...}
// Settings: ~/.config/ao3-rm/settings.json  {"library_folder"}
// Cache:    ~/.cache/ao3-rm/                downloaded html + built epub (transient)
package main

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"

	"golang.org/x/net/html"
	"golang.org/x/net/html/atom"
)

// AppLoad system messages.
const (
	msgTerminate    = -1
	msgNewFrontend  = -2
	msgLostFrontend = -3
	maxMessageLength = 10 * 1024 * 1024
)

// Application messages. Must match ui/main.qml.
const (
	msgBrowse    = 1 // frontend -> backend: browse request JSON
	msgSave      = 2 // frontend -> backend: {"id","title","author"}
	msgTagSearch = 3 // frontend -> backend: {"kind":"fandom"|"tag","term":...}
	msgFolder    = 4 // frontend -> backend: {"folder":"..."} set the save destination

	msgResults    = 100 // backend -> frontend: listing JSON
	msgSaved      = 101 // backend -> frontend: save result JSON
	msgError      = 102 // backend -> frontend: {"message"}
	msgTagMatches = 103 // backend -> frontend: autocomplete matches JSON
	msgFolderSet  = 104 // backend -> frontend: {"folder":"..."} the stored destination
)

const ao3Host = "https://archiveofourown.org"

// ---- AppLoad socket ----

type conn struct {
	fd int
	mu sync.Mutex
}

func dial(path string) (*conn, error) {
	fd, err := syscall.Socket(syscall.AF_UNIX, syscall.SOCK_SEQPACKET, 0)
	if err != nil {
		return nil, err
	}
	if err := syscall.Connect(fd, &syscall.SockaddrUnix{Name: path}); err != nil {
		syscall.Close(fd)
		return nil, err
	}
	return &conn{fd: fd}, nil
}

func (c *conn) close() { syscall.Close(c.fd) }

func (c *conn) send(typ int32, contents string) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	hdr := make([]byte, 8)
	binary.LittleEndian.PutUint32(hdr[0:4], uint32(typ))
	binary.LittleEndian.PutUint32(hdr[4:8], uint32(len(contents)))
	if _, err := syscall.Write(c.fd, hdr); err != nil {
		return err
	}
	if contents == "" {
		return nil
	}
	_, err := syscall.Write(c.fd, []byte(contents))
	return err
}

func (c *conn) receive() (typ int32, contents string, ok bool) {
	hdr := make([]byte, 8)
	for {
		n, err := syscall.Read(c.fd, hdr)
		if err == syscall.EINTR {
			continue
		}
		if err != nil || n < len(hdr) {
			return 0, "", false
		}
		break
	}
	typ = int32(binary.LittleEndian.Uint32(hdr[0:4]))
	length := int32(binary.LittleEndian.Uint32(hdr[4:8]))
	if length < 0 || int64(length) > maxMessageLength {
		return 0, "", false
	}
	if length == 0 {
		// AppLoad always sends the contents packet, even when empty: consume it
		// if it is queued (appload-run on a PC doesn't send it).
		var b [1]byte
		syscall.Recvfrom(c.fd, b[:], syscall.MSG_DONTWAIT)
		return typ, "", true
	}
	buf := make([]byte, length)
	n, err := syscall.Read(c.fd, buf)
	if err != nil || n < int(length) {
		return 0, "", false
	}
	return typ, string(buf[:n]), true
}

// ---- config, state, cache ----

func homeDir() string {
	if h := os.Getenv("HOME"); h != "" {
		return h
	}
	return "/home/root"
}

func configDir() string  { return filepath.Join(homeDir(), ".config", "ao3-rm") }
func cacheDir() string   { return filepath.Join(homeDir(), ".cache", "ao3-rm") }
func statePath() string  { return filepath.Join(configDir(), "state.json") }

type browseReq struct {
	TagHref     string   `json:"tag_href"` // e.g. /tags/Harry%20Potter/works
	TagName     string   `json:"tag_name"` // display name for the tag
	Rating      string   `json:"rating"`   // "" any, "9" Not Rated, "10" Gen, "11" Teen, "12" Mature, "13" Explicit
	ShowMature  bool     `json:"show_mature"` // false = hide Mature/Explicit works (AO3 excluded_tag_names)
	Complete    bool     `json:"complete"` // only complete works
	Sort        string   `json:"sort"`     // "" latest (revised_at), "kudos_count", "word_count", "hits"
	IncludeTags []string `json:"include_tags"`
	ExcludeTags []string `json:"exclude_tags"`
	FandomTags  []string `json:"fandom_tags"`
	WarningIDs  []string `json:"warning_ids"` // archive warning ids (14,16,17,18,19,20)
	Page        int      `json:"page"`
}

// cleanTags trims, drops empties and dedupes tag names case-insensitively.
func cleanTags(in []string) []string {
	var out []string
	seen := map[string]bool{}
	for _, t := range in {
		t = strings.TrimSpace(t)
		if t == "" {
			continue
		}
		key := strings.ToLower(t)
		if seen[key] {
			continue
		}
		seen[key] = true
		out = append(out, t)
	}
	return out
}

func loadState() browseReq {
	var st browseReq
	data, err := os.ReadFile(statePath())
	if err == nil {
		json.Unmarshal(data, &st)
	}
	return st
}

func saveState(st browseReq) {
	if os.MkdirAll(configDir(), 0o755) != nil {
		return
	}
	st.Page = 0
	data, err := json.Marshal(st)
	if err == nil {
		os.WriteFile(statePath(), data, 0o600)
	}
}

// ---- settings (kept apart from the browse state so a browse request from the
// frontend can never reset the destination folder) ----

const defaultLibraryFolder = "AO3"

type appSettings struct {
	LibraryFolder string `json:"library_folder"`
}

func settingsPath() string { return filepath.Join(configDir(), "settings.json") }

// cleanLibraryFolder turns user input into the folder path rm-librarian takes.
// "/" separates nested folders (ensureFolder creates missing ones); commas are
// dropped because importDocument's "path,folder" splits on the last comma.
// Empty input (or nothing usable) means the default folder.
func cleanLibraryFolder(in string) string {
	in = strings.ReplaceAll(in, ",", " ")
	var parts []string
	for _, p := range strings.Split(in, "/") {
		p = strings.Join(strings.Fields(p), " ")
		if p == "" || p == "." || p == ".." {
			continue
		}
		parts = append(parts, p)
	}
	if len(parts) == 0 {
		return defaultLibraryFolder
	}
	out := strings.Join(parts, "/")
	if runes := []rune(out); len(runes) > 120 {
		out = strings.TrimRight(string(runes[:120]), "/ ")
	}
	if out == "" {
		return defaultLibraryFolder
	}
	return out
}

func loadSettings() appSettings {
	var s appSettings
	if data, err := os.ReadFile(settingsPath()); err == nil {
		json.Unmarshal(data, &s)
	}
	s.LibraryFolder = cleanLibraryFolder(s.LibraryFolder)
	return s
}

func saveSettings(s appSettings) {
	if os.MkdirAll(configDir(), 0o755) != nil {
		return
	}
	data, err := json.Marshal(s)
	if err == nil {
		os.WriteFile(settingsPath(), data, 0o600)
	}
}

// ---- AO3 client ----

type ao3 struct {
	http *http.Client
	mu   sync.Mutex
	page map[string][]byte // listing pages by URL
}

func newAO3() *ao3 {
	jar, _ := cookiejar.New(nil)
	return &ao3{
		http: &http.Client{
			Jar:     jar,
			Timeout: 45 * time.Second,
		},
		page: map[string][]byte{},
	}
}

func setAO3Headers(req *http.Request) {
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
	req.Header.Set("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
	req.Header.Set("Accept-Language", "en-GB,en;q=0.9")
	req.Header.Set("sec-ch-ua", `"Chromium";v="131", "Not_A Brand";v="24"`)
	req.Header.Set("sec-ch-ua-mobile", "?0")
	req.Header.Set("sec-ch-ua-platform", `"macOS"`)
	req.Header.Set("Sec-Fetch-Dest", "document")
	req.Header.Set("Sec-Fetch-Mode", "navigate")
	req.Header.Set("Sec-Fetch-Site", "none")
	req.Header.Set("Sec-Fetch-User", "?1")
	req.Header.Set("Upgrade-Insecure-Requests", "1")
}

var botCheckRe = regexp.MustCompile(`bot servers are currently overloaded|cf-chl|_cf_chl_opt`)

// errCannotConnect is what the user sees when the network call itself fails
// (DNS, timeout, no network) — never the raw error, which embeds the long URL.
var errCannotConnect = errors.New("Can't connect to AO3")

func (a *ao3) get(path string) ([]byte, error) {
	if !strings.HasPrefix(path, "http") {
		path = ao3Host + path
	}
	req, err := http.NewRequest("GET", path, nil)
	if err != nil {
		return nil, err
	}
	setAO3Headers(req)
	resp, err := a.http.Do(req)
	if err != nil {
		return nil, errCannotConnect
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode == http.StatusTooManyRequests {
		return nil, errors.New("AO3 is rate-limiting this tablet — wait a minute and try again")
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("AO3 returned HTTP %d", resp.StatusCode)
	}
	if botCheckRe.Match(body) {
		return nil, errors.New("AO3 thinks this is a bot (try again in a minute)")
	}
	return body, nil
}

// listingPath builds the AO3 URL for a browse request.
func listingPath(st browseReq) string {
	q := url.Values{}
	page := st.Page
	if page < 1 {
		page = 1
	}
	if page > 1 {
		q.Set("page", strconv.Itoa(page))
	}
	searchPrefix := "work_search" // /works/search namespace
	if strings.HasPrefix(st.TagHref, "/tags/") {
		searchPrefix = "include_work_search" // tag pages nest the filters under include_
	}
	if st.Rating != "" {
		q.Set(searchPrefix+"[rating_ids][]", st.Rating)
	}
	if st.Complete {
		q.Set("work_search[complete]", "T")
	}
	// "Other tags to include / exclude" (the website's tag filters). Field
	// names stay work_search[...] on tag pages too — unlike the rating filter.
	if inc := cleanTags(st.IncludeTags); len(inc) > 0 {
		q.Set("work_search[other_tag_names]", strings.Join(inc, ", "))
	}
	// "Show mature works" off (the default): AO3 has no negative rating filter, but
	// excluding the rating names as tags works ("You searched for" stays clean and the
	// results exclude Mature/Explicit). On: the user's exclusions only.
	exc := cleanTags(st.ExcludeTags)
	if !st.ShowMature {
		exc = cleanTags(append(exc, "Explicit", "Mature"))
	}
	if len(exc) > 0 {
		q.Set("work_search[excluded_tag_names]", strings.Join(exc, ", "))
	}
	// AO3's "Fandoms" field: work_search[fandom_names], comma-separated names.
	if fan := cleanTags(st.FandomTags); len(fan) > 0 {
		q.Set("work_search[fandom_names]", strings.Join(fan, ", "))
	}
	for _, id := range cleanTags(st.WarningIDs) {
		q.Add(searchPrefix+"[archive_warning_ids][]", id)
	}
	if st.Sort != "" {
		q.Set("work_search[sort_column]", st.Sort)
		q.Set("work_search[sort_direction]", "desc")
	} else if !strings.HasPrefix(st.TagHref, "/tags/") {
		// global search: default to most recently updated
		q.Set("work_search[sort_column]", "revised_at")
		q.Set("work_search[sort_direction]", "desc")
	}
	base := "/works/search"
	if strings.HasPrefix(st.TagHref, "/tags/") {
		base = strings.SplitN(st.TagHref, "?", 2)[0]
		if !strings.HasSuffix(base, "/works") {
			base = strings.TrimRight(base, "/") + "/works"
		}
	} else {
		q.Set("commit", "Search")
	}
	if enc := q.Encode(); enc != "" {
		return base + "?" + enc
	}
	return base
}

func (a *ao3) fetchListing(st browseReq) ([]byte, error) {
	path := listingPath(st)
	a.mu.Lock()
	if cached, ok := a.page[path]; ok {
		a.mu.Unlock()
		return cached, nil
	}
	a.mu.Unlock()

	body, err := a.get(path)
	if err != nil {
		return nil, err
	}
	a.mu.Lock()
	if len(a.page) > 64 { // keep the cache small
		a.page = map[string][]byte{}
	}
	a.page[path] = body
	a.mu.Unlock()
	return body, nil
}

// autocomplete asks AO3's tag autocomplete for canonical tags matching a term.
// kind is "fandom" or "tag" (any tag type: fandom/character/relationship/freeform).
// AO3 answers a JSON array of {"id","name"} objects; the name is the canonical
// tag name to send back in the filters.
func (a *ao3) autocomplete(kind, term string) ([]string, error) {
	term = strings.TrimSpace(term)
	if len(term) < 2 {
		return []string{}, nil
	}
	typ := "tag"
	if kind == "fandom" {
		typ = "fandom"
	}
	req, err := http.NewRequest("GET", ao3Host+"/autocomplete/"+typ+"?term="+url.QueryEscape(term), nil)
	if err != nil {
		return nil, err
	}
	setAO3Headers(req)
	req.Header.Set("Accept", "application/json")
	req.Header.Set("Sec-Fetch-Dest", "empty")
	req.Header.Set("Sec-Fetch-Mode", "cors")
	req.Header.Set("Sec-Fetch-Site", "same-origin")
	resp, err := a.http.Do(req)
	if err != nil {
		return nil, errCannotConnect
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode == http.StatusTooManyRequests {
		return nil, errors.New("AO3 is rate-limiting this tablet — wait a minute")
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("AO3 autocomplete returned HTTP %d", resp.StatusCode)
	}
	var items []struct {
		ID   string `json:"id"`
		Name string `json:"name"`
	}
	if err := json.Unmarshal(body, &items); err != nil {
		return nil, fmt.Errorf("autocomplete returned unexpected data")
	}
	out := make([]string, 0, len(items))
	seen := map[string]bool{}
	for _, it := range items {
		name := strings.TrimSpace(it.Name)
		if name == "" || seen[name] {
			continue
		}
		seen[name] = true
		out = append(out, name)
		if len(out) >= 20 {
			break
		}
	}
	return out, nil
}

// ---- AO3 HTML parsing ----

type tagRef struct {
	Name string `json:"name"`
	Href string `json:"href"`
}

type workCard struct {
	ID            string   `json:"id"`
	Title         string   `json:"title"`
	Author        string   `json:"author"`
	Fandoms       []tagRef `json:"fandoms"`
	Rating        string   `json:"rating"`
	Warnings      string   `json:"warnings_text"`
	WarningTags   []tagRef `json:"warning_tags"`
	Category      string   `json:"category"`
	Complete      bool     `json:"complete"`
	Updated       string   `json:"updated"`
	Relationships []tagRef `json:"relationships"`
	Characters    []tagRef `json:"characters"`
	Freeforms     []tagRef `json:"freeforms"`
	Summary       string   `json:"summary"`
	Words         string   `json:"words"`
	Chapters      string   `json:"chapters"`
	Language      string   `json:"language"`
	Kudos         string   `json:"kudos"`
	Bookmarks     string   `json:"bookmarks"`
	Hits          string   `json:"hits"`
}

type listing struct {
	Works   []workCard `json:"works"`
	Page    int        `json:"page"`
	HasNext bool       `json:"has_next"`
	HasPrev bool       `json:"has_prev"`
}

func attr(n *html.Node, key string) string {
	for _, a := range n.Attr {
		if a.Key == key {
			return a.Val
		}
	}
	return ""
}

func hasClass(n *html.Node, cls string) bool {
	for _, c := range strings.Fields(attr(n, "class")) {
		if c == cls {
			return true
		}
	}
	return false
}

func nodeText(n *html.Node) string {
	if n == nil {
		return ""
	}
	var b strings.Builder
	var walk func(*html.Node)
	walk = func(x *html.Node) {
		if x.Type == html.TextNode {
			b.WriteString(x.Data)
			b.WriteByte(' ')
		}
		if x.DataAtom == atom.Script || x.DataAtom == atom.Style {
			return
		}
		for c := x.FirstChild; c != nil; c = c.NextSibling {
			walk(c)
		}
	}
	walk(n)
	return strings.Join(strings.Fields(b.String()), " ")
}

func findFirst(n *html.Node, f func(*html.Node) bool) *html.Node {
	if n == nil {
		return nil
	}
	if f(n) {
		return n
	}
	for c := n.FirstChild; c != nil; c = c.NextSibling {
		if hit := findFirst(c, f); hit != nil {
			return hit
		}
	}
	return nil
}

func collect(n *html.Node, f func(*html.Node) bool, out *[]*html.Node) {
	if n == nil {
		return
	}
	if f(n) {
		*out = append(*out, n)
	}
	for c := n.FirstChild; c != nil; c = c.NextSibling {
		collect(c, f, out)
	}
}

// tagRefs pulls every <a class="tag"> below n.
func tagRefs(n *html.Node) []tagRef {
	if n == nil {
		return nil
	}
	var as []*html.Node
	collect(n, func(x *html.Node) bool { return x.DataAtom == atom.A && hasClass(x, "tag") }, &as)
	out := make([]tagRef, 0, len(as))
	for _, a := range as {
		out = append(out, tagRef{Name: nodeText(a), Href: attr(a, "href")})
	}
	return out
}

func parseListing(body []byte, page int) (listing, error) {
	doc, err := html.Parse(bytes.NewReader(body))
	if err != nil {
		return listing{}, err
	}
	out := listing{Page: page}

	var blurbs []*html.Node
	collect(doc, func(n *html.Node) bool { return n.DataAtom == atom.Li && hasClass(n, "blurb") }, &blurbs)
	for _, li := range blurbs {
		w := workCard{}
		// title + author
		if h4 := findFirst(li, func(n *html.Node) bool { return n.DataAtom == atom.H4 }); h4 != nil {
			if a := findFirst(h4, func(n *html.Node) bool { return n.DataAtom == atom.A }); a != nil {
				w.Title = nodeText(a)
				href := attr(a, "href") // /works/12345 or /works/12345/chapters/..
				if m := regexp.MustCompile(`/works/(\d+)`).FindStringSubmatch(href); m != nil {
					w.ID = m[1]
				}
			}
			var authors []*html.Node
			collect(h4, func(n *html.Node) bool {
				return n.DataAtom == atom.A && strings.Contains(" "+attr(n, "rel")+" ", " author ")
			}, &authors)
			var names []string
			for _, a := range authors {
				if t := nodeText(a); t != "" {
					names = append(names, t)
				}
			}
			if len(names) > 0 {
				w.Author = strings.Join(names, ", ")
			} else {
				w.Author = "Anonymous"
			}
		}
		if w.ID == "" {
			continue
		}

		// fandoms
		if h5 := findFirst(li, func(n *html.Node) bool { return n.DataAtom == atom.H5 && hasClass(n, "fandoms") }); h5 != nil {
			w.Fandoms = tagRefs(h5)
		}

		// required-tags: rating, warnings, category, complete
		if ul := findFirst(li, func(n *html.Node) bool { return n.DataAtom == atom.Ul && hasClass(n, "required-tags") }); ul != nil {
			var spans []*html.Node
			collect(ul, func(n *html.Node) bool { return n.DataAtom == atom.Span && attr(n, "title") != "" }, &spans)
			for _, sp := range spans {
				cls := attr(sp, "class")
				title := attr(sp, "title")
				switch {
				case strings.Contains(cls, "rating"):
					w.Rating = title
				case strings.Contains(cls, "warnings"):
					w.Warnings = title
				case strings.Contains(cls, "category"):
					w.Category = title
				case strings.Contains(cls, "complete"):
					w.Complete = strings.Contains(cls, "complete-yes")
				}
			}
		}

		// tags
		if ul := findFirst(li, func(n *html.Node) bool { return n.DataAtom == atom.Ul && hasClass(n, "tags") }); ul != nil {
			var lis []*html.Node
			collect(ul, func(n *html.Node) bool { return n.DataAtom == atom.Li }, &lis)
			for _, tli := range lis {
				cls := attr(tli, "class")
				refs := tagRefs(tli)
				if len(refs) == 0 {
					continue
				}
				switch {
				case strings.Contains(cls, "warnings"):
					w.WarningTags = append(w.WarningTags, refs...)
				case strings.Contains(cls, "relationships"):
					w.Relationships = append(w.Relationships, refs...)
				case strings.Contains(cls, "characters"):
					w.Characters = append(w.Characters, refs...)
				default:
					w.Freeforms = append(w.Freeforms, refs...)
				}
			}
		}

		// summary
		if bq := findFirst(li, func(n *html.Node) bool { return n.DataAtom == atom.Blockquote && hasClass(n, "summary") }); bq != nil {
			w.Summary = nodeText(bq)
		}

		// updated date
		if p := findFirst(li, func(n *html.Node) bool { return n.DataAtom == atom.P && hasClass(n, "datetime") }); p != nil {
			w.Updated = nodeText(p)
		}

		// stats
		if dl := findFirst(li, func(n *html.Node) bool { return n.DataAtom == atom.Dl && hasClass(n, "stats") }); dl != nil {
			key := ""
			for c := dl.FirstChild; c != nil; c = c.NextSibling {
				switch c.DataAtom {
				case atom.Dt:
					key = strings.ToLower(strings.TrimSuffix(nodeText(c), ":"))
				case atom.Dd:
					val := nodeText(c)
					switch key {
					case "language":
						w.Language = val
					case "words":
						w.Words = val
					case "chapters":
						w.Chapters = val
					case "kudos":
						w.Kudos = val
					case "bookmarks":
						w.Bookmarks = val
					case "hits":
						w.Hits = val
					}
				}
			}
		}

		out.Works = append(out.Works, w)
	}

	// pagination
	if ol := findFirst(doc, func(n *html.Node) bool { return n.DataAtom == atom.Ol && hasClass(n, "pagination") }); ol != nil {
		if li := findFirst(ol, func(n *html.Node) bool { return n.DataAtom == atom.Li && hasClass(n, "next") }); li != nil {
			out.HasNext = findFirst(li, func(n *html.Node) bool { return n.DataAtom == atom.A }) != nil
		}
		if li := findFirst(ol, func(n *html.Node) bool { return n.DataAtom == atom.Li && hasClass(n, "previous") }); li != nil {
			out.HasPrev = findFirst(li, func(n *html.Node) bool { return n.DataAtom == atom.A }) != nil
		}
	}
	if page > 1 && len(out.Works) > 0 {
		out.HasPrev = true
	}
	return out, nil
}

// parsePageNotice returns a short notice if the page says the search failed.
func parsePageNotice(body []byte) string {
	if bytes.Contains(body, []byte("Your search failed because of a syntax error")) {
		return "AO3 rejected the search filters (syntax error)"
	}
	return ""
}

// ---- EPUB ----

// buildEPUB wraps the downloaded work HTML (XHTML) in a small EPUB 3 file
// (nav document + legacy NCX, dcterms:modified), shaped like the EPUBs the
// tablet's reader treats as reflowable text (EPUB 2-only files got converted
// to fixed pages and lost the text settings menu).
func buildEPUB(title, author, id string, workHTML []byte) ([]byte, error) {
	doc, err := html.Parse(bytes.NewReader(workHTML))
	if err != nil {
		return nil, err
	}
	body := findFirst(doc, func(n *html.Node) bool { return n.DataAtom == atom.Body })
	if body == nil {
		return nil, errors.New("downloaded page has no body")
	}
	var inner bytes.Buffer
	for c := body.FirstChild; c != nil; c = c.NextSibling {
		if err := html.Render(&inner, c); err != nil {
			return nil, err
		}
	}

	esc := func(s string) string {
		r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;", "'", "&apos;")
		return r.Replace(s)
	}

	chapter := `<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8"/>
<title>` + esc(title) + `</title>
<style type="text/css">
body { font-family: serif; line-height: 1.4; margin: 1em; }
h1, h2, h3 { text-align: left; }
.meta dl.tags dt { font-weight: bold; margin-top: 0.5em; }
.userstuff p { margin: 0.6em 0; }
</style>
</head>
<body>
` + inner.String() + `
</body>
</html>
`

	uid := "ao3-" + id
	modified := time.Now().UTC().Format("2006-01-02T15:04:05Z")
	opf := `<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
 <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
  <dc:title>` + esc(title) + `</dc:title>
  <dc:creator>` + esc(author) + `</dc:creator>
  <dc:language>en</dc:language>
  <dc:identifier id="bookid">` + uid + `</dc:identifier>
  <dc:source>https://archiveofourown.org/works/` + esc(id) + `</dc:source>
  <meta property="dcterms:modified">` + modified + `</meta>
 </metadata>
 <manifest>
  <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
  <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
  <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>
 </manifest>
 <spine toc="ncx">
  <itemref idref="chapter"/>
 </spine>
</package>
`
	navDoc := `<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head>
<meta http-equiv="Content-Type" content="text/html; charset=utf-8"/>
<title>` + esc(title) + `</title>
</head>
<body>
<nav epub:type="toc" id="toc">
<h1>Contents</h1>
<ol>
<li><a href="chapter.xhtml">` + esc(title) + `</a></li>
</ol>
</nav>
</body>
</html>
`
	ncx := `<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
 <head>
  <meta name="dtb:uid" content="` + uid + `"/>
  <meta name="dtb:depth" content="1"/>
  <meta name="dtb:totalPageCount" content="0"/>
  <meta name="dtb:maxPageNumber" content="0"/>
 </head>
 <docTitle><text>` + esc(title) + `</text></docTitle>
 <navMap>
  <navPoint id="np1" playOrder="1">
   <navLabel><text>` + esc(title) + `</text></navLabel>
   <content src="chapter.xhtml"/>
  </navPoint>
 </navMap>
</ncx>
`
	container := `<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
 <rootfiles>
  <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
 </rootfiles>
</container>
`

	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)

	// mimetype first, stored (uncompressed)
	mh := &zip.FileHeader{Name: "mimetype", Method: zip.Store}
	mw, err := zw.CreateHeader(mh)
	if err != nil {
		return nil, err
	}
	if _, err := mw.Write([]byte("application/epub+zip")); err != nil {
		return nil, err
	}
	add := func(name, content string) error {
		w, err := zw.Create(name)
		if err != nil {
			return err
		}
		_, err = w.Write([]byte(content))
		return err
	}
	if err := add("META-INF/container.xml", container); err != nil {
		return nil, err
	}
	if err := add("OEBPS/content.opf", opf); err != nil {
		return nil, err
	}
	if err := add("OEBPS/toc.ncx", ncx); err != nil {
		return nil, err
	}
	if err := add("OEBPS/nav.xhtml", navDoc); err != nil {
		return nil, err
	}
	if err := add("OEBPS/chapter.xhtml", chapter); err != nil {
		return nil, err
	}
	if err := zw.Close(); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

// ---- xovi-message-broker / rm-librarian ----

const (
	mbIn  = "/run/xovi-mb"
	mbOut = "/run/xovi-mb-out"
)

// librarian sends '<signal>:<value>' to xovi-message-broker and waits for the
// reply on xovi-mb-out. The leading '>' keeps the return value.
func librarian(signal, value string) (string, error) {
	inPath, outPath := os.Getenv("AO3_MB_IN"), os.Getenv("AO3_MB_OUT")
	if inPath == "" {
		inPath = mbIn
	}
	if outPath == "" {
		outPath = mbOut
	}
	// Attach a reader to the reply pipe first, so the broker's write can't fail.
	outF, err := os.OpenFile(outPath, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return "", fmt.Errorf("librarian unavailable (%v)", err)
	}
	defer outF.Close()

	inF, err := os.OpenFile(inPath, os.O_WRONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return "", fmt.Errorf("librarian unavailable (%v)", err)
	}
	line := ">e" + signal // 'e' = extension (librarian) part of the broker
	if value != "" {
		line += ":" + value
	}
	_, werr := inF.WriteString(line + "\n")
	inF.Close()
	if werr != nil {
		return "", fmt.Errorf("librarian write failed (%v)", werr)
	}

	deadline := time.Now().Add(30 * time.Second)
	var buf []byte
	chunk := make([]byte, 4096)
	for time.Now().Before(deadline) {
		n, rerr := outF.Read(chunk)
		if n > 0 {
			buf = append(buf, chunk[:n]...)
			if bytes.Contains(buf, []byte("\n")) {
				break
			}
			continue // keep reading: the broker's reply may not end in a newline
		}
		if errors.Is(rerr, io.EOF) && len(buf) > 0 {
			// rm-librarian writes its reply without a trailing newline and then
			// closes the pipe (verified on the Move): that EOF is the end of it.
			break
		}
		// A FIFO opened read-only returns EOF while no writer is attached: that
		// just means the reply hasn't been written yet.
		if rerr != nil && !errors.Is(rerr, syscall.EAGAIN) && !errors.Is(rerr, syscall.EWOULDBLOCK) && !errors.Is(rerr, io.EOF) {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	reply := strings.TrimSpace(string(buf))
	if reply == "" {
		return "", fmt.Errorf("librarian did not answer")
	}
	if strings.HasPrefix(reply, "ERROR") {
		return "", errors.New(reply)
	}
	return reply, nil
}

// epubFileName turns a work title into a safe EPUB file name. rm-librarian
// strips ".epub" and uses the rest as the document name in the library, and its
// parameter is "path,folder", so commas are not allowed.
func epubFileName(title, id string) string {
	var b strings.Builder
	for _, r := range title {
		switch {
		case unicode.IsLetter(r) || unicode.IsDigit(r) || r == ' ' || strings.ContainsRune("-_.'()&+!?", r):
			b.WriteRune(r)
		default:
			b.WriteByte(' ')
		}
	}
	name := strings.Join(strings.Fields(b.String()), " ")
	if runes := []rune(name); len(runes) > 90 {
		name = strings.TrimSpace(string(runes[:90]))
	}
	if name == "" {
		name = "AO3 work " + id
	}
	return name + ".epub"
}

// saveToLibrary downloads the work as HTML, turns it into an EPUB and imports
// it into the xochitl library through rm-librarian, into the given folder path.
func (a *ao3) saveToLibrary(id, title, author, folder string) (string, error) {
	body, err := a.get("/downloads/" + url.PathEscape(id) + "/work.html")
	if err != nil {
		return "", err
	}
	if !bytes.Contains(body, []byte("<html")) {
		return "", errors.New("download did not return HTML")
	}
	epub, err := buildEPUB(title, author, id, body)
	if err != nil {
		return "", err
	}
	dir := filepath.Join(cacheDir(), url.PathEscape(id))
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	// rm-librarian's importDocument copies the file into the xochitl document
	// store and only replies once the copy is done, so our copy is disposable
	// once the call returns — success or failure.
	defer os.RemoveAll(dir)
	// The importer strips ".epub" and uses the file name as the document's
	// display name, so the file is named after the work's title.
	path := filepath.Join(dir, epubFileName(title, id))
	if err := os.WriteFile(path, epub, 0o644); err != nil {
		return "", err
	}

	// ensureFolder creates the folder (and any missing parents) and returns
	// its UUID; importing by UUID sidesteps rm-librarian's name-resolution
	// rules and its "path,folder" comma separator.
	folderID, err := librarian("ensureFolder", folder)
	if err != nil {
		return "", err
	}
	if folderID == "" || strings.HasPrefix(folderID, "ERROR") {
		return "", fmt.Errorf("could not use library folder %q: %s", folder, strings.TrimPrefix(folderID, "ERROR: "))
	}
	reply, err := librarian("importDocument", path+","+folderID)
	if err != nil {
		return "", err
	}
	return reply, nil // the document UUID
}

// ---- app ----

type app struct {
	c     *conn
	ao3   *ao3
	mu    sync.Mutex // guards state + last + folder
	state browseReq
	last  string // last listing JSON, replayed to a newly attached frontend
	folder string // library folder saves go to (settings.json)
}

func (a *app) sendJSON(typ int32, v any) {
	data, err := json.Marshal(v)
	if err != nil {
		return
	}
	a.c.send(typ, string(data))
}

func (a *app) sendError(err error) {
	a.sendJSON(msgError, map[string]string{"message": err.Error()})
}

func (a *app) browse(req browseReq) {
	// serialise requests: AO3 is slow and rate-limited
	a.mu.Lock()
	a.state = req
	a.mu.Unlock()
	saveState(req)

	body, err := a.ao3.fetchListing(req)
	if err != nil {
		a.sendError(err)
		return
	}
	if notice := parsePageNotice(body); notice != "" {
		a.sendError(errors.New(notice))
		return
	}
	list, err := parseListing(body, req.Page)
	if err != nil {
		a.sendError(err)
		return
	}
	data, err := json.Marshal(struct {
	listing
	TagHref     string   `json:"tag_href"`
	TagName     string   `json:"tag_name"`
	Rating      string   `json:"rating"`
	ShowMature  bool     `json:"show_mature"`
	Complete    bool     `json:"complete"`
	Sort        string   `json:"sort"`
	IncludeTags []string `json:"include_tags"`
	ExcludeTags []string `json:"exclude_tags"`
	FandomTags  []string `json:"fandom_tags"`
	WarningIDs  []string `json:"warning_ids"`
	}{list, req.TagHref, req.TagName, req.Rating, req.ShowMature, req.Complete, req.Sort,
	cleanTags(req.IncludeTags), cleanTags(req.ExcludeTags), cleanTags(req.FandomTags), cleanTags(req.WarningIDs)})
	if err != nil {
		a.sendError(err)
		return
	}
	a.mu.Lock()
	a.last = string(data)
	a.mu.Unlock()
	a.c.send(msgResults, string(data))
}

func (a *app) save(id, title, author string) {
	a.mu.Lock()
	folder := a.folder
	a.mu.Unlock()
	uuid, err := a.ao3.saveToLibrary(id, title, author, folder)
	if err != nil {
		a.sendJSON(msgSaved, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	a.sendJSON(msgSaved, map[string]any{"ok": true, "uuid": uuid, "title": title, "folder": folder})
}

// sendFolder tells the frontend where saves will go.
func (a *app) sendFolder() {
	a.mu.Lock()
	folder := a.folder
	a.mu.Unlock()
	a.sendJSON(msgFolderSet, map[string]string{"folder": folder})
}

// setLibraryFolder cleans and stores the save destination, returning the
// stored value so the frontend can adopt exactly what is on disk.
func (a *app) setLibraryFolder(in string) string {
	folder := cleanLibraryFolder(in)
	a.mu.Lock()
	a.folder = folder
	a.mu.Unlock()
	saveSettings(appSettings{LibraryFolder: folder})
	return folder
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "Usage:", os.Args[0], "<appload socket path>")
		os.Exit(1)
	}
	// The cache only holds EPUBs staged for librarian to import, and librarian
	// copies them; anything still here is left over from an earlier run.
	os.RemoveAll(cacheDir())

	c, err := dial(os.Args[1])
	if err != nil {
		fmt.Fprintf(os.Stderr, "connect: %v\n", err)
		os.Exit(1)
	}
	defer c.close()

	a := &app{
		c:      c,
		ao3:    newAO3(),
		state:  loadState(),
		folder: loadSettings().LibraryFolder,
	}

	go a.browse(a.state) // first page on open

	for {
		typ, contents, ok := c.receive()
		if !ok {
			return
		}
		switch typ {
		case msgTerminate:
			return
		case msgNewFrontend:
			// A frontend that attaches after the first reply would miss it.
			a.mu.Lock()
			last, st := a.last, a.state
			a.mu.Unlock()
			a.sendFolder()
			if last != "" {
				a.c.send(msgResults, last)
			} else {
				go a.browse(st)
			}
		case msgBrowse:
			var req browseReq
			if json.Unmarshal([]byte(contents), &req) != nil {
				continue
			}
			if req.Page < 1 {
				req.Page = 1
			}
			go a.browse(req)
		case msgSave:
			var req struct {
				ID     string `json:"id"`
				Title  string `json:"title"`
				Author string `json:"author"`
			}
			if json.Unmarshal([]byte(contents), &req) != nil || req.ID == "" {
				continue
			}
			go a.save(req.ID, req.Title, req.Author)
		case msgFolder:
			var req struct {
				Folder string `json:"folder"`
			}
			if json.Unmarshal([]byte(contents), &req) != nil {
				continue
			}
			a.sendJSON(msgFolderSet, map[string]string{"folder": a.setLibraryFolder(req.Folder)})
		case msgTagSearch:
			var req struct {
				Kind string `json:"kind"` // "fandom" | "tag"
				Term string `json:"term"`
			}
			if json.Unmarshal([]byte(contents), &req) != nil || strings.TrimSpace(req.Term) == "" {
				continue
			}
			go func(kind, term string) {
				items, err := a.ao3.autocomplete(kind, term)
				if err != nil {
					a.sendJSON(msgTagMatches, map[string]any{"kind": kind, "term": term,
						"items": []string{}, "error": err.Error()})
					return
				}
				a.sendJSON(msgTagMatches, map[string]any{"kind": kind, "term": term, "items": items})
			}(req.Kind, req.Term)
		default:
			fmt.Fprintf(os.Stderr, "unknown message type %d\n", typ)
		}
	}
}
