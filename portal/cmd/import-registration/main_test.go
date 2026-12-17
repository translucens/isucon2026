package main

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestRehearsalDatabaseName(t *testing.T) {
	for _, name := range []string{"isuxportal", "postgres", "rehearsal_", "rehearsal_bad;DROP DATABASE isuxportal", "rehearsal_../x"} {
		if err := validateRehearsalDatabase(name); err == nil {
			t.Errorf("unsafe database name accepted: %q", name)
		}
	}
	if err := validateRehearsalDatabase("rehearsal_test"); err != nil {
		t.Fatal(err)
	}
}

func TestReadPrivateGCSSnapshot(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "GET" || !strings.Contains(r.URL.Path, "private-bucket") || !strings.Contains(r.URL.Path, "rehearsal/fixture/snapshot.json") {
			t.Errorf("unexpected request: %s %s", r.Method, r.URL.Path)
		}
		io.WriteString(w, `{"version":1}`)
	}))
	defer server.Close()
	t.Setenv("STORAGE_EMULATOR_HOST", strings.TrimPrefix(server.URL, "http://"))
	r, err := openSnapshot(context.Background(), "gs://private-bucket/rehearsal/fixture/snapshot.json")
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	data, err := io.ReadAll(r)
	if err != nil || string(data) != `{"version":1}` {
		t.Fatalf("snapshot read failed: %v", err)
	}
}
