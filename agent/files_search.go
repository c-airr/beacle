package main

import (
	"bytes"
	"context"
	"io"
	"os"
	"path"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"

	"beacle/shared"
)

const (
	fsSearchMaxMatches = 200
	fsSearchMaxEntries = 10000
	fsSearchMaxBytes   = 64 << 20
	fsSearchMaxDepth   = 40
)

// Search runs on the agent so only matching lines travel over the tunnel.
func (m *FileManager) Search(ctx context.Context, dir, query string, hidden bool) (shared.FSSearchResponse, error) {
	dir, err := m.clean(dir)
	if err != nil {
		return shared.FSSearchResponse{}, err
	}
	if !utf8.ValidString(query) || strings.TrimSpace(query) == "" ||
		utf8.RuneCountInString(query) > 200 || strings.ContainsAny(query, "\r\n\x00") {
		return shared.FSSearchResponse{}, fsBad("search requires 1–200 characters on a single line")
	}
	root, err := os.OpenRoot(m.local(dir))
	if err != nil {
		return shared.FSSearchResponse{}, err
	}
	defer root.Close()
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()

	search := fileSearch{
		root:     root,
		dir:      dir,
		pattern:  regexp.MustCompile("(?i)" + regexp.QuoteMeta(query)),
		hidden:   hidden,
		response: shared.FSSearchResponse{Matches: []shared.FSSearchMatch{}},
	}
	if err := search.walk(ctx, ".", 0); err != nil {
		return shared.FSSearchResponse{}, err
	}
	return search.response, nil
}

type fileSearch struct {
	root          *os.Root
	dir           string
	pattern       *regexp.Regexp
	hidden        bool
	entries, read int
	response      shared.FSSearchResponse
}

func (s *fileSearch) walk(ctx context.Context, dir string, depth int) error {
	if depth > fsSearchMaxDepth {
		s.response.Partial = true
		return nil
	}
	f, err := s.root.Open(dir)
	if err != nil {
		return err
	}
	defer f.Close()
	for {
		if s.stop(ctx) {
			return nil
		}
		entries, err := f.ReadDir(128)
		for _, entry := range entries {
			if s.stop(ctx) {
				return nil
			}
			s.entries++
			name := entry.Name()
			if (!s.hidden && strings.HasPrefix(name, ".")) || strings.HasSuffix(name, fsPartSuffix) {
				continue
			}
			rel := path.Join(dir, name)
			switch {
			case entry.IsDir():
				if err := s.walk(ctx, rel, depth+1); err != nil {
					s.response.Partial = true
				}
			case entry.Type().IsRegular():
				s.scan(ctx, rel)
			}
		}
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return err
		}
	}
}

func (s *fileSearch) stop(ctx context.Context) bool {
	if ctx.Err() == nil && s.entries < fsSearchMaxEntries && s.read < fsSearchMaxBytes &&
		len(s.response.Matches) < fsSearchMaxMatches {
		return false
	}
	s.response.Partial = true
	return true
}

func (s *fileSearch) scan(ctx context.Context, rel string) {
	f, err := s.root.OpenFile(rel, fsSearchOpenFlags, 0)
	if err != nil {
		s.response.Partial = true
		return
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		s.response.Partial = true
		return
	}
	if !info.Mode().IsRegular() || info.Size() == 0 || info.Size() > fsTextMax {
		return
	}
	remaining := min(fsTextMax+1, fsSearchMaxBytes-s.read)
	if int64(remaining) < info.Size() {
		s.read = fsSearchMaxBytes
		s.response.Partial = true
		return
	}
	data, err := io.ReadAll(io.LimitReader(f, int64(remaining)))
	s.read += len(data)
	if err != nil {
		s.response.Partial = true
		return
	}
	if len(data) > fsTextMax || bytes.IndexByte(data, 0) >= 0 || !utf8.Valid(data) {
		return
	}
	wirePath := path.Join(s.dir, rel)
	lineNo := 0
	for line := range bytes.SplitSeq(data, []byte{'\n'}) {
		lineNo++
		if ctx.Err() != nil {
			s.response.Partial = true
			return
		}
		match := s.pattern.FindIndex(line)
		if match == nil {
			continue
		}
		if len(s.response.Matches) == fsSearchMaxMatches {
			s.response.Partial = true
			return
		}
		s.response.Matches = append(s.response.Matches, shared.FSSearchMatch{
			Path: wirePath, Line: lineNo, Preview: searchPreview(line, match[0], match[1]),
		})
	}
}

func searchPreview(line []byte, matchStart, matchEnd int) string {
	start := max(0, matchStart-60)
	for start > 0 && !utf8.RuneStart(line[start]) {
		start--
	}
	end := min(len(line), matchEnd+100)
	for end < len(line) && !utf8.RuneStart(line[end]) {
		end++
	}
	preview := strings.TrimSpace(string(line[start:end]))
	if start > 0 {
		preview = "…" + preview
	}
	if end < len(line) {
		preview += "…"
	}
	return preview
}
