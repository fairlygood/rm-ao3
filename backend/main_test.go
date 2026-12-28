package main

import (
	"archive/zip"
	"bytes"
	"os"
	"path/filepath"
	"net/url"
	"strings"
	"syscall"
	"time"
	"testing"
)

func sampleDir(t *testing.T) string {
	d := os.Getenv("AO3_SAMPLE_DIR")
	if d == "" {
		t.Skip("AO3_SAMPLE_DIR not set")
	}
	return d
}

func TestParseListing(t *testing.T) {
	d := sampleDir(t)
	body, err := os.ReadFile(filepath.Join(d, "tagworks3.html"))
	if err != nil {
		t.Fatal(err)
	}
	list, err := parseListing(body, 1)
	if err != nil {
		t.Fatal(err)
	}
	if len(list.Works) != 20 {
		t.Fatalf("want 20 works, got %d", len(list.Works))
	}
	if !list.HasNext {
		t.Errorf("want has_next on filtered tag listing")
	}
	w := list.Works[0]
	t.Logf("first: id=%s title=%q author=%q rating=%q complete=%v chapters=%q kudos=%q",
		w.ID, w.Title, w.Author, w.Rating, w.Complete, w.Chapters, w.Kudos)
	if w.ID == "" || w.Title == "" || w.Rating == "" {
		t.Errorf("incomplete parse: %+v", w)
	}
	if len(w.Fandoms) == 0 {
		t.Errorf("no fandoms parsed")
	}
	if len(w.Relationships)+len(w.Characters)+len(w.Freeforms) == 0 {
		t.Errorf("no tags parsed")
	}
	t.Logf("relationships=%d characters=%d freeforms=%d warnings=%d summary=%d chars",
		len(w.Relationships), len(w.Characters), len(w.Freeforms), len(w.WarningTags), len(w.Summary))
	for _, f := range w.Fandoms {
		if f.Href == "" || f.Name == "" {
			t.Errorf("tag ref incomplete: %+v", f)
		}
	}
	// complete filter was set on the tag listing: every work should be complete
	for _, x := range list.Works {
		if !x.Complete {
			t.Errorf("work %s should be complete: chapters=%q", x.ID, x.Chapters)
		}
		if x.Rating != "General Audiences" && x.Rating != "Teen And Up Audiences" {
			// rating filter requested 11 (Teen), report only
			t.Logf("work %s rating=%q", x.ID, x.Rating)
		}
	}
}

func TestBuildEPUB(t *testing.T) {
	d := sampleDir(t)
	body, err := os.ReadFile(filepath.Join(d, "dl2.html"))
	if err != nil {
		t.Fatal(err)
	}
	epub, err := buildEPUB("Test <Title> & co", "Someone", "97648291", body)
	if err != nil {
		t.Fatal(err)
	}
	zr, err := zip.NewReader(bytes.NewReader(epub), int64(len(epub)))
	if err != nil {
		t.Fatal(err)
	}
	names := map[string]int{}
	for i, f := range zr.File {
		names[f.Name] = i
	}
	for _, want := range []string{"mimetype", "META-INF/container.xml", "OEBPS/content.opf", "OEBPS/toc.ncx", "OEBPS/nav.xhtml", "OEBPS/chapter.xhtml"} {
		if _, ok := names[want]; !ok {
			t.Errorf("missing %s in epub (have %v)", want, names)
		}
	}
	if zr.File[0].Name != "mimetype" || zr.File[0].Method != zip.Store {
		t.Errorf("mimetype must be first and stored; got %s method %d", zr.File[0].Name, zr.File[0].Method)
	}
	rc, _ := zr.File[names["OEBPS/chapter.xhtml"]].Open()
	var buf bytes.Buffer
	buf.ReadFrom(rc)
	rc.Close()
	if !bytes.Contains(buf.Bytes(), []byte("userstuff")) {
		t.Errorf("chapter doesn't contain the work text")
	}
	if !bytes.Contains(buf.Bytes(), []byte("Test &lt;Title&gt; &amp; co")) {
		t.Errorf("title not escaped into chapter")
	}
	t.Logf("epub %d bytes, chapter %d bytes", len(epub), buf.Len())
	out := filepath.Join(d, "built.epub")
	os.WriteFile(out, epub, 0o644)
}

func TestListingPath(t *testing.T) {
	p := listingPath(browseReq{ShowMature: true})
	if p != "/works/search?commit=Search&work_search%5Bsort_column%5D=revised_at&work_search%5Bsort_direction%5D=desc" {
		t.Errorf("global default path = %s", p)
	}
	p = listingPath(browseReq{TagHref: "/tags/Dr%20Eggman/works", Rating: "11", ShowMature: true, Complete: true, Sort: "kudos_count", Page: 3})
	if want := "/tags/Dr%20Eggman/works?include_work_search%5Brating_ids%5D%5B%5D=11&page=3&work_search%5Bcomplete%5D=T&work_search%5Bsort_column%5D=kudos_count&work_search%5Bsort_direction%5D=desc"; p != want {
		t.Errorf("tag path = %s\nwant %s", p, want)
	}
}

// With "show mature works" off (the zero value, i.e. the default) the listing hides
// Mature/Explicit by excluding the rating names as tags; on adds nothing.
func TestListingPathShowMature(t *testing.T) {
	p := listingPath(browseReq{})
	u, err := url.Parse(p)
	if err != nil {
		t.Fatal(err)
	}
	if got := u.Query().Get("work_search[excluded_tag_names]"); got != "Explicit, Mature" {
		t.Errorf("default excludes = %q (want Explicit, Mature)", got)
	}
	u, _ = url.Parse(listingPath(browseReq{ShowMature: true}))
	if got := u.Query().Get("work_search[excluded_tag_names]"); got != "" {
		t.Errorf("show_mature should not exclude anything: %q", got)
	}
	// user's own exclude tags are kept, and duplicates are not repeated
	u, _ = url.Parse(listingPath(browseReq{ExcludeTags: []string{"angst"}}))
	if got := u.Query().Get("work_search[excluded_tag_names]"); got != "angst, Explicit, Mature" {
		t.Errorf("user exclude + hide = %q", got)
	}
	u, _ = url.Parse(listingPath(browseReq{ExcludeTags: []string{"Mature", "angst"}}))
	if got := u.Query().Get("work_search[excluded_tag_names]"); got != "Mature, angst, Explicit" {
		t.Errorf("dedupe = %q", got)
	}
	// tag pages carry the same exclusion
	u, _ = url.Parse(listingPath(browseReq{TagHref: "/tags/Angst/works"}))
	if got := u.Query().Get("work_search[excluded_tag_names]"); got != "Explicit, Mature" {
		t.Errorf("tag page excludes = %q", got)
	}
}

func TestEPUBFileName(t *testing.T) {
	got := epubFileName("a/b: c, d", "1")
	if got != "a b c d.epub" {
		t.Errorf("sanitise: %q", got)
	}
	if got := epubFileName("", "42"); got != "AO3 work 42.epub" {
		t.Errorf("empty title: %q", got)
	}
	if got := epubFileName("【jknep】戒指", "7"); !strings.HasSuffix(got, ".epub") || strings.ContainsAny(got, ",/") {
		t.Errorf("unicode title: %q", got)
	} else {
		t.Logf("unicode title -> %q", got)
	}
	long := strings.Repeat("abc ", 40)
	if got := epubFileName(long, "9"); len([]rune(got)) > 100 {
		t.Errorf("long title not trimmed: %d runes", len([]rune(got)))
	}
}

func TestCleanLibraryFolder(t *testing.T) {
	cases := []struct{ in, want string }{
		{"", "AO3"},
		{"   ", "AO3"},
		{"AO3", "AO3"},
		{"  Projects / AO3  ", "Projects/AO3"},
		{"/Projects/2026/Fics/", "Projects/2026/Fics"},
		{"Projects//AO3", "Projects/AO3"},
		{"Fics, AO3", "Fics AO3"},          // commas would break importDocument's "path,folder"
		{"..", "AO3"},                      // path components that go nowhere
		{"Projects/../AO3", "Projects/AO3"}, // ".." dropped, not walked
		{strings.Repeat("a/", 150), strings.TrimRight(string([]rune(strings.Repeat("a/", 150))[:120]), "/ ")},
	}
	for _, c := range cases {
		if got := cleanLibraryFolder(c.in); got != c.want {
			t.Errorf("cleanLibraryFolder(%q) = %q, want %q", c.in, got, c.want)
		}
	}
	if got := cleanLibraryFolder(strings.Repeat("ab/", 100)); len([]rune(got)) > 120 {
		t.Errorf("not length-capped: %d runes", len([]rune(got)))
	}
}

// The destination folder lives in settings.json, separate from the browse
// state, so a browse request from the frontend can never reset it.
func TestSettingsPersist(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	if got := loadSettings().LibraryFolder; got != "AO3" {
		t.Errorf("default folder = %q", got)
	}
	saveState(browseReq{Sort: "kudos_count"}) // unrelated browse state
	os.MkdirAll(configDir(), 0o755)
	if err := os.WriteFile(settingsPath(), []byte(`{"library_folder":"Projects/Fics"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := loadSettings().LibraryFolder; got != "Projects/Fics" {
		t.Errorf("loaded folder = %q", got)
	}
	saveSettings(appSettings{LibraryFolder: "Projects/Fics"})
	if got := loadSettings().LibraryFolder; got != "Projects/Fics" {
		t.Errorf("saved folder = %q", got)
	}
	// a state.json rewrite leaves the setting alone
	saveState(browseReq{Sort: "hits"})
	if got := loadSettings().LibraryFolder; got != "Projects/Fics" {
		t.Errorf("state save reset folder to %q", got)
	}
	// unreadable/corrupt settings fall back to the default
	os.WriteFile(settingsPath(), []byte("not json"), 0o600)
	if got := loadSettings().LibraryFolder; got != "AO3" {
		t.Errorf("corrupt settings = %q", got)
	}
}

func TestLibrarianFIFO(t *testing.T) {
	dir := t.TempDir()
	in := filepath.Join(dir, "mb")
	out := filepath.Join(dir, "mb-out")
	for _, p := range []string{in, out} {
		if err := syscall.Mkfifo(p, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	got := make(chan string, 1)
	go func() {
		rf, err := os.OpenFile(in, os.O_RDONLY, 0) // blocks until the backend opens the write side
		if err != nil {
			return
		}
		buf := make([]byte, 256)
		n, _ := rf.Read(buf)
		rf.Close()
		got <- strings.TrimSpace(string(buf[:n]))
		wf, err := os.OpenFile(out, os.O_WRONLY, 0)
		if err == nil {
			wf.WriteString("folder-uuid-123\n")
			wf.Close()
		}
	}()
	time.Sleep(150 * time.Millisecond) // let the fake broker attach its reader
	t.Setenv("AO3_MB_IN", in)
	t.Setenv("AO3_MB_OUT", out)
	reply, err := librarian("ensureFolder", "AO3")
	if err != nil {
		t.Fatal(err)
	}
	if reply != "folder-uuid-123" {
		t.Errorf("reply = %q", reply)
	}
	if line := <-got; line != ">eensureFolder:AO3" {
		t.Errorf("broker got %q", line)
	}

	// rm-librarian's real reply has no trailing newline and then closes the
	// pipe (seen on the Move): must return promptly, not wait for the deadline
	go func() {
		rf, err := os.OpenFile(in, os.O_RDONLY, 0)
		if err != nil {
			return
		}
		buf := make([]byte, 256)
		rf.Read(buf)
		rf.Close()
		wf, err := os.OpenFile(out, os.O_WRONLY, 0)
		if err == nil {
			wf.WriteString("9f2e3d10-doc-uuid")
			wf.Close()
		}
	}()
	time.Sleep(150 * time.Millisecond)
	start := time.Now()
	reply, err = librarian("importDocument", "/tmp/x.epub,AO3")
	if err != nil {
		t.Fatal(err)
	}
	if reply != "9f2e3d10-doc-uuid" {
		t.Errorf("no-newline reply = %q", reply)
	}
	if d := time.Since(start); d > 3*time.Second {
		t.Errorf("no-newline reply took %v (waited for the deadline?)", d)
	}

	// no broker attached: because the reply reader still works (a FIFO can be
	// opened read-only), the write side is what fails -> error, not a hang
	t.Setenv("AO3_MB_IN", filepath.Join(dir, "missing"))
	if _, err := librarian("ensureFolder", "AO3"); err == nil {
		t.Errorf("expected an error when the broker pipe is missing")
	}
}

func TestListingPathIncludeExclude(t *testing.T) {
	p := listingPath(browseReq{
		IncludeTags: []string{" fluff ", "Fluff", "Hurt/Comfort"},
		ExcludeTags: []string{"Major Character Death"},
		Sort:        "kudos_count",
		ShowMature:  true,
	})
	u, err := url.Parse(p)
	if err != nil {
		t.Fatal(err)
	}
	q := u.Query()
	if got := q.Get("work_search[other_tag_names]"); got != "fluff, Hurt/Comfort" {
		t.Errorf("include = %q", got)
	}
	if got := q.Get("work_search[excluded_tag_names]"); got != "Major Character Death" {
		t.Errorf("exclude = %q", got)
	}
	// tag pages use the very same field names
	p = listingPath(browseReq{TagHref: "/tags/Angst/works", IncludeTags: []string{"fluff"}})
	u, _ = url.Parse(p)
	if got := u.Query().Get("work_search[other_tag_names]"); got != "fluff" {
		t.Errorf("tag page include = %q", got)
	}
	if strings.Contains(p, "include_work_search%5Bother") {
		t.Errorf("include fields must not use include_ prefix: %s", p)
	}
}

func TestListingPathFandom(t *testing.T) {
	p := listingPath(browseReq{FandomTags: []string{"Merlin (TV)", "merlin (tv)", " "}})
	u, err := url.Parse(p)
	if err != nil {
		t.Fatal(err)
	}
	if got := u.Query().Get("work_search[fandom_names]"); got != "Merlin (TV)" {
		t.Errorf("fandom = %q", got)
	}
}

func TestListingPathWarnings(t *testing.T) {
	u, err := url.Parse(listingPath(browseReq{WarningIDs: []string{"18", "19"}}))
	if err != nil {
		t.Fatal(err)
	}
	q := u.Query()
	if got := q["work_search[archive_warning_ids][]"]; len(got) != 2 || got[0] != "18" || got[1] != "19" {
		t.Errorf("global warnings = %v", got)
	}
	u, _ = url.Parse(listingPath(browseReq{TagHref: "/tags/Angst/works", WarningIDs: []string{"18"}}))
	if got := u.Query()["include_work_search[archive_warning_ids][]"]; len(got) != 1 || got[0] != "18" {
		t.Errorf("tag page warnings = %v", got)
	}
}

// Live AO3 call (needs network): AO3_LIVE=1 go test -run AutocompleteLive
func TestAutocompleteLive(t *testing.T) {
	if os.Getenv("AO3_LIVE") == "" {
		t.Skip("set AO3_LIVE=1 for a live AO3 autocomplete call")
	}
	a := newAO3()
	fan, err := a.autocomplete("fandom", "Herm")
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("fandom Herm -> %v", fan)
	if len(fan) == 0 {
		t.Errorf("no fandom matches")
	}
	tags, err := a.autocomplete("tag", "Herm")
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("tag Herm -> %d matches, first %v", len(tags), tags[:min(3, len(tags))])
	if len(tags) == 0 {
		t.Errorf("no tag matches")
	}
}
