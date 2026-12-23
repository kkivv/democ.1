package main

import (
	"encoding/json"
	"maps"
	"os"
	"runtime"
	"testing"
	"time"
)

func TestNodeCache(t *testing.T) {
	cache := newNodeCache(t.TempDir())
	first := map[string]string{"first": "127.0.0.1:1"}
	next := map[string]string{"second": "127.0.0.1:2"}
	for _, nodes := range []map[string]string{first, next} {
		cache.Store(nodes)
		if got := cache.Load(); !maps.Equal(got, nodes) {
			t.Fatalf("cache snapshot = %v, want %v", got, nodes)
		}
	}
	info, err := os.Stat(cache.path)
	// Windows reports the read-only bit, not POSIX owner permissions.
	if err != nil || (runtime.GOOS != "windows" && info.Mode().Perm() != 0o600) {
		t.Fatalf("incorrect cache permissions: %v, %v", info, err)
	}
	expired, err := json.Marshal(nodeSnapshot{SavedAt: time.Now().Add(-nodeCacheTTL - time.Minute), Nodes: first})
	if err != nil {
		t.Fatal(err)
	}
	for _, invalid := range [][]byte{expired, []byte(`{"nodes":`), make([]byte, nodeCacheLimit+1)} {
		if err := os.WriteFile(cache.path, invalid, 0o600); err != nil {
			t.Fatal(err)
		}
		if got := cache.Load(); got != nil {
			t.Fatalf("invalid cache accepted: %v", got)
		}
	}
}
