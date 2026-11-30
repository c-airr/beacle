//go:build linux

package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"beacle/shared"
)

func TestShellCommandJob(t *testing.T) {
	const route = "/api/system/command/0123456789abcdef0123456789abcdef"
	s := &APIServer{cfg: &Config{Token: "test"}}
	req := httptest.NewRequest(http.MethodGet, route, nil)
	w := httptest.NewRecorder()
	s.Routes().ServeHTTP(w, req)
	if w.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated request returned %d", w.Code)
	}
	s.cfg.DisableTerminal = true
	if code, _ := s.Dispatch(http.MethodPost, route, []byte(`{"command":"true"}`)); code != http.StatusForbidden {
		t.Fatalf("command with terminal disabled returned %d", code)
	}
	s.cfg.DisableTerminal = false

	if code, _ := s.Dispatch(http.MethodPost, route, []byte(`{"command":"printf first\nprintf second"}`)); code != http.StatusBadRequest {
		t.Fatalf("multiline command returned %d", code)
	}
	body := []byte(`{"command":"printf stdout; printf stderr >&2; exit 7"}`)
	if code, resp := s.Dispatch(http.MethodPost, route, body); code != http.StatusAccepted {
		t.Fatalf("start returned %d: %s", code, resp)
	}
	deadline := time.Now().Add(5 * time.Second)
	for {
		code, resp := s.Dispatch(http.MethodGet, route, nil)
		var result shared.ShellCommandStatus
		if code != http.StatusOK || json.Unmarshal(resp, &result) != nil {
			t.Fatalf("status returned %d: %s", code, resp)
		}
		if !result.Running {
			if result.Output != "stdoutstderr" || result.ExitCode == nil || *result.ExitCode != 7 || result.Error != "" {
				t.Fatalf("unexpected command result: %s", resp)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("command did not finish")
		}
		time.Sleep(10 * time.Millisecond)
	}
	if code, resp := s.Dispatch(http.MethodPost, route, []byte(`{"command":"exit 0"}`)); code != http.StatusOK {
		t.Fatalf("repeat with same ID started a new command: %d %s", code, resp)
	}
}

func TestShellCommandOutputLimit(t *testing.T) {
	result := runShellCommand("head -c 40000 /dev/zero")
	if result.ExitCode == nil || *result.ExitCode != 0 || len(result.Output) != shellCommandOutputLimit || !result.Truncated {
		t.Fatalf("unexpected bounded output: code=%v bytes=%d truncated=%t error=%q",
			result.ExitCode, len(result.Output), result.Truncated, result.Error)
	}
}

func TestShellCommandIdleAndRuntimeLimits(t *testing.T) {
	t.Run("output keeps a command alive even after truncation", func(t *testing.T) {
		result := runShellCommandWithLimits(
			"head -c 40000 /dev/zero; for i in 1 2 3 4 5 6 7 8; do printf progress; sleep 0.1; done",
			500*time.Millisecond, 5*time.Second,
		)
		if result.ExitCode == nil || *result.ExitCode != 0 || !result.Truncated {
			t.Fatalf("active command was interrupted: %q", result.Error)
		}
	})
	t.Run("silence stops the command", func(t *testing.T) {
		result := runShellCommandWithLimits("sleep 5", 100*time.Millisecond, 3*time.Second)
		if result.Error != errShellCommandIdle.Error() {
			t.Fatalf("silent command: %q", result.Error)
		}
	})
	t.Run("continuous output cannot extend the hard limit", func(t *testing.T) {
		result := runShellCommandWithLimits("while true; do printf progress; sleep 0.05; done",
			time.Second, 300*time.Millisecond)
		if !strings.Contains(result.Error, "runtime limit") {
			t.Fatalf("active command exceeded the hard limit: %q", result.Error)
		}
	})
}
