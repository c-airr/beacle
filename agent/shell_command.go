package main

import (
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"runtime"
	"strings"
	"sync"

	"beacle/shared"
)

const shellCommandHistory = 8

type shellCommands struct {
	mu      sync.Mutex
	running bool
	order   []string
	results map[string]shared.ShellCommandStatus
}

func (s *APIServer) allowShellCommand(w http.ResponseWriter, id string) bool {
	if s.cfg.DisableTerminal {
		jsonErr(w, http.StatusForbidden, "shell access is disabled on this server")
		return false
	}
	if runtime.GOOS != "linux" {
		jsonErr(w, http.StatusNotImplemented, "shell commands require a Linux agent")
		return false
	}
	if _, err := hex.DecodeString(id); len(id) != 32 || err != nil {
		jsonErr(w, http.StatusBadRequest, "invalid command id")
		return false
	}
	return true
}

func (s *APIServer) handleStartShellCommand(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !s.allowShellCommand(w, id) {
		return
	}
	var req struct {
		Command string `json:"command"`
	}
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 32<<10))
	if decoder.Decode(&req) != nil || decoder.Decode(new(any)) != io.EOF || len(req.Command) > 4096 ||
		strings.TrimSpace(req.Command) == "" || strings.ContainsAny(req.Command, "\x00\r\n") {
		jsonErr(w, http.StatusBadRequest, "enter a single non-empty command of up to 4096 bytes")
		return
	}

	jobs := &s.commands
	jobs.mu.Lock()
	if status, exists := jobs.results[id]; exists {
		jobs.mu.Unlock()
		jsonOut(w, http.StatusOK, status)
		return
	}
	if jobs.running {
		jobs.mu.Unlock()
		jsonErr(w, http.StatusConflict, "a command is already running on this server")
		return
	}
	if jobs.results == nil {
		jobs.results = make(map[string]shared.ShellCommandStatus)
	}
	if len(jobs.order) == shellCommandHistory {
		delete(jobs.results, jobs.order[0])
		jobs.order = jobs.order[1:]
	}
	status := shared.ShellCommandStatus{Running: true}
	jobs.results[id] = status
	jobs.order = append(jobs.order, id)
	jobs.running = true
	jobs.mu.Unlock()

	// The command survives a tunnel reconnect, for example when updating it.
	go func() {
		result := runShellCommand(req.Command)
		jobs.mu.Lock()
		jobs.results[id] = result
		jobs.running = false
		jobs.mu.Unlock()
	}()
	jsonOut(w, http.StatusAccepted, status)
}

func (s *APIServer) handleShellCommandStatus(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if !s.allowShellCommand(w, id) {
		return
	}
	s.commands.mu.Lock()
	status, exists := s.commands.results[id]
	s.commands.mu.Unlock()
	if !exists {
		jsonErr(w, http.StatusNotFound, "command result unavailable")
		return
	}
	jsonOut(w, http.StatusOK, status)
}
