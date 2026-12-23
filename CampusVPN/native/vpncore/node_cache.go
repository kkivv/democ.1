package main

import (
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"time"
)

const nodeCacheLimit = 8 << 10
const nodeCacheTTL = 24 * time.Hour

type nodeCache struct{ path string }

type nodeSnapshot struct {
	SavedAt time.Time         `json:"savedAt"`
	Nodes   map[string]string `json:"nodes"`
}

func newNodeCache(directory string) *nodeCache {
	if !filepath.IsAbs(directory) || filepath.Clean(directory) == "/" {
		return nil
	}
	return &nodeCache{path: filepath.Join(directory, "vpn-nodes-v1.json")}
}

func (cache *nodeCache) Load() map[string]string {
	file, err := os.Open(cache.path)
	if err != nil {
		return nil
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() > nodeCacheLimit {
		return nil
	}
	data, err := io.ReadAll(io.LimitReader(file, nodeCacheLimit+1))
	if err != nil || len(data) > nodeCacheLimit {
		return nil
	}
	var snapshot nodeSnapshot
	if json.Unmarshal(data, &snapshot) != nil {
		return nil
	}
	if age := time.Since(snapshot.SavedAt); age < 0 || age >= nodeCacheTTL {
		return nil
	}
	return snapshot.Nodes
}

func (cache *nodeCache) Store(nodes map[string]string) {
	if len(nodes) == 0 {
		return
	}
	data, err := json.Marshal(nodeSnapshot{SavedAt: time.Now(), Nodes: nodes})
	if err != nil || len(data) > nodeCacheLimit {
		return
	}
	file, err := os.CreateTemp(filepath.Dir(cache.path), ".vpn-nodes-*")
	if err != nil {
		return
	}
	defer os.Remove(file.Name())
	_, writeErr := file.Write(data)
	closeErr := file.Close()
	if writeErr == nil && closeErr == nil {
		_ = os.Rename(file.Name(), cache.path)
	}
}
