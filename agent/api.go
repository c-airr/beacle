package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"

	"beacle/shared"
)

// APIServer is the HTTP interface the backend uses to command this agent.
type APIServer struct {
	cfg   *Config
	col   Collector
	proxy *ProxyManager
	upd   *Updater
	files *FileManager
	plugins *PluginHost

	commands shellCommands
	// kickSession drops the panel WebSocket so transport changes take effect.
	kickSession func()
}

func jsonOut(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func jsonErr(w http.ResponseWriter, code int, msg string) {
	jsonOut(w, code, shared.APIError{Error: msg})
}

// auth enforces the shared bearer token on every request.
func (s *APIServer) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		h := r.Header.Get("Authorization")
		if !strings.HasPrefix(h, "Bearer ") || strings.TrimPrefix(h, "Bearer ") != s.cfg.Token {
			jsonErr(w, http.StatusUnauthorized, "invalid token")
			return
		}
		next(w, r)
	}
}

// filesOn refuses explorer routes on servers whose config opts out.
func (s *APIServer) filesOn(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if s.cfg.DisableFiles || s.files == nil {
			jsonErr(w, http.StatusForbidden, "file access is disabled on this server")
			return
		}
		next(w, r)
	}
}

func fsOut(w http.ResponseWriter, v any, err error) {
	if err != nil {
		jsonErr(w, fsStatus(err), err.Error())
		return
	}
	jsonOut(w, 200, v)
}

func (s *APIServer) Routes() http.Handler {
	mux := http.NewServeMux()
	a := s.auth

	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, map[string]any{"ok": true, "version": AgentVersion})
	})

	// Self-measurement. Answers "what is this agent spending its time on"
	// without needing a shell on the box:
	//   curl http://127.0.0.1:9930/api/vps/<id>/agent/debug/selfstat
	mux.HandleFunc("GET /api/debug/selfstat", a(func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, collectSelfStat())
	}))

	// system
	mux.HandleFunc("POST /api/transport/wireguard", a(s.handleTransportWireGuard))
	mux.HandleFunc("POST /api/transport/tailscale", a(s.handleTransportTailscale))
	mux.HandleFunc("GET /api/transport/status", a(s.handleTransportStatus))
	mux.HandleFunc("GET /api/system/public-ips", a(s.handlePublicIPs))
	mux.HandleFunc("POST /api/system/command/{id}", a(s.handleStartShellCommand))
	mux.HandleFunc("GET /api/system/command/{id}", a(s.handleShellCommandStatus))

	mux.HandleFunc("GET /api/system", a(func(w http.ResponseWriter, r *http.Request) {
		m, err := s.col.Metrics()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, m)
	}))
	mux.HandleFunc("GET /api/system/processes", a(func(w http.ResponseWriter, r *http.Request) {
		p, err := s.col.Processes()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, p)
	}))
	mux.HandleFunc("GET /api/system/ports", a(func(w http.ResponseWriter, r *http.Request) {
		p, err := s.col.Ports()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, p)
	}))
	mux.HandleFunc("GET /api/system/ports/{port}", a(func(w http.ResponseWriter, r *http.Request) {
		port, err := strconv.Atoi(r.PathValue("port"))
		if err != nil {
			jsonErr(w, 400, "bad port")
			return
		}
		p, err := s.col.PortDetail(port)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, p)
	}))
	mux.HandleFunc("GET /api/system/logs", a(func(w http.ResponseWriter, r *http.Request) {
		files, err := s.col.SystemLogFiles()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, files)
	}))
	mux.HandleFunc("GET /api/system/logs/{id}", a(func(w http.ResponseWriter, r *http.Request) {
		tail, _ := strconv.Atoi(r.URL.Query().Get("tail"))
		logs, err := s.col.SystemLogs(r.PathValue("id"), tail, r.URL.Query().Get("grep"))
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]string{"logs": logs})
	}))
	mux.HandleFunc("GET /api/system/updates", a(func(w http.ResponseWriter, r *http.Request) {
		u, err := s.col.OSUpdates()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, u)
	}))
	mux.HandleFunc("POST /api/system/updates/apply", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.col.OSUpdateApply(); err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("GET /api/system/updates/status", a(func(w http.ResponseWriter, r *http.Request) {
		st, err := s.col.OSUpdateStatus()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, st)
	}))
	mux.HandleFunc("GET /api/system/cron", a(func(w http.ResponseWriter, r *http.Request) {
		st, err := s.col.CronState()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, st)
	}))
	mux.HandleFunc("POST /api/system/cron", a(func(w http.ResponseWriter, r *http.Request) {
		var spec shared.CronEntrySpec
		if err := json.NewDecoder(r.Body).Decode(&spec); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		created, err := s.col.CronCreate(spec)
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, created)
	}))
	mux.HandleFunc("PUT /api/system/cron/{id}", a(func(w http.ResponseWriter, r *http.Request) {
		var spec shared.CronEntrySpec
		if err := json.NewDecoder(r.Body).Decode(&spec); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		if err := s.col.CronUpdate(r.PathValue("id"), spec); err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("DELETE /api/system/cron/{id}", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.col.CronDelete(r.PathValue("id")); err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("POST /api/ssh/temp-logins", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.TempLoginRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		login, err := createTempLogin(req)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, login)
	}))
	mux.HandleFunc("GET /api/ssh/temp-logins", a(func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, listTempLogins())
	}))
	mux.HandleFunc("DELETE /api/ssh/temp-logins/{user}", a(func(w http.ResponseWriter, r *http.Request) {
		if err := deleteTempLogin(r.PathValue("user")); err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("GET /api/terminal/users", a(func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, terminalUsers())
	}))
	mux.HandleFunc("GET /api/firewall/status", a(func(w http.ResponseWriter, r *http.Request) {
		st, err := s.col.FirewallStatus()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, st)
	}))
	mux.HandleFunc("POST /api/firewall/dry-run", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.FirewallDryRunRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		dry, err := s.col.FirewallDryRun(req)
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, dry)
	}))
	mux.HandleFunc("POST /api/firewall/allow", a(func(w http.ResponseWriter, r *http.Request) {
		var spec shared.FirewallRuleSpec
		if err := json.NewDecoder(r.Body).Decode(&spec); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		spec.Action = "allow"
		res, err := s.col.FirewallAllow(spec)
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, res)
	}))
	mux.HandleFunc("POST /api/firewall/deny", a(func(w http.ResponseWriter, r *http.Request) {
		var spec shared.FirewallRuleSpec
		if err := json.NewDecoder(r.Body).Decode(&spec); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		spec.Action = "deny"
		res, err := s.col.FirewallDeny(spec)
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, res)
	}))
	mux.HandleFunc("POST /api/firewall/delete", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.FirewallDeleteRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		res, err := s.col.FirewallDelete(req)
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, res)
	}))
	mux.HandleFunc("POST /api/system/reboot", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.RebootRequest
		_ = json.NewDecoder(r.Body).Decode(&req) // empty body = no restore
		res, err := s.col.Reboot(req.Restore)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, res)
	}))
	mux.HandleFunc("POST /api/system/poweroff", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.col.Poweroff(); err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("GET /api/system/restore", a(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.col.RestoreStatus()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, res)
	}))
	mux.HandleFunc("POST /api/plugins/sync", a(func(w http.ResponseWriter, r *http.Request) {
		if s.cfg.DisablePlugins || s.plugins == nil {
			jsonErr(w, http.StatusForbidden, "plugins are disabled on this server")
			return
		}
		var bundles []shared.PluginBundle
		if err := json.NewDecoder(r.Body).Decode(&bundles); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		if err := s.plugins.Sync(bundles); err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		_, status := s.plugins.Snapshot()
		jsonOut(w, 200, status)
	}))
	mux.HandleFunc("POST /api/plugins/call", a(func(w http.ResponseWriter, r *http.Request) {
		if s.cfg.DisablePlugins || s.plugins == nil {
			jsonErr(w, http.StatusForbidden, "plugins are disabled on this server")
			return
		}
		var c shared.PluginCall
		if err := json.NewDecoder(r.Body).Decode(&c); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		res, err := s.plugins.Call(c)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"result": res})
	}))
	mux.HandleFunc("POST /api/watchdog/config", a(func(w http.ResponseWriter, r *http.Request) {
		var cfg shared.WatchdogConfig
		if err := json.NewDecoder(r.Body).Decode(&cfg); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		if err := s.col.SetWatchdogConfig(cfg); err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("POST /api/watchdog/send", a(func(w http.ResponseWriter, r *http.Request) {
		var msg shared.WebhookMessage
		if err := json.NewDecoder(r.Body).Decode(&msg); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		res, err := s.col.SendWatchdogMessage(msg)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, res)
	}))
	mux.HandleFunc("GET /api/watchdog/status", a(func(w http.ResponseWriter, r *http.Request) {
		st, err := s.col.WatchdogStatus()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, st)
	}))
	mux.HandleFunc("POST /api/system/processes/{pid}/kill", a(func(w http.ResponseWriter, r *http.Request) {
		pid, err := strconv.Atoi(r.PathValue("pid"))
		if err != nil {
			jsonErr(w, 400, "bad pid")
			return
		}
		var req shared.KillProcessRequest
		if r.Body != nil {
			b, _ := io.ReadAll(r.Body)
			if len(b) > 0 {
				if err := json.Unmarshal(b, &req); err != nil {
					jsonErr(w, 400, "bad json")
					return
				}
			}
		}
		if err := s.col.KillProcess(pid, req.Signal); err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))

	// docker
	mux.HandleFunc("GET /api/docker/containers", a(func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, s.col.Docker().Containers)
	}))
	mux.HandleFunc("GET /api/docker", a(func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, s.col.Docker())
	}))
	mux.HandleFunc("POST /api/docker/containers/{id}/{action}", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.col.DockerAction(r.PathValue("id"), r.PathValue("action")); err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("GET /api/docker/containers/{id}/logs", a(func(w http.ResponseWriter, r *http.Request) {
		tail, _ := strconv.Atoi(r.URL.Query().Get("tail"))
		logs, err := s.col.DockerLogs(r.PathValue("id"), tail)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]string{"logs": logs})
	}))
	mux.HandleFunc("GET /api/docker/containers/{id}/stats", a(func(w http.ResponseWriter, r *http.Request) {
		st, err := s.col.DockerStats(r.PathValue("id"))
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, st)
	}))
	mux.HandleFunc("GET /api/docker/images", a(func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, s.col.Docker().Images)
	}))
	mux.HandleFunc("GET /api/docker/compose", a(func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, s.col.Docker().Compose)
	}))
	mux.HandleFunc("POST /api/docker/containers/{id}/exec", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.DockerExecRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		res, err := s.col.DockerExec(r.PathValue("id"), req.Command)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, res)
	}))
	mux.HandleFunc("POST /api/docker/compose/{project}/{action}", a(func(w http.ResponseWriter, r *http.Request) {
		res, err := s.col.ComposeAction(r.PathValue("project"), r.PathValue("action"))
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, res)
	}))
	mux.HandleFunc("GET /api/docker/prune/preview", a(func(w http.ResponseWriter, r *http.Request) {
		preview, err := s.col.PrunePreview()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, preview)
	}))
	mux.HandleFunc("POST /api/docker/prune", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.DockerPruneRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		res, err := s.col.DockerPrune(req)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, res)
	}))

	// services
	mux.HandleFunc("GET /api/services/systemd", a(func(w http.ResponseWriter, r *http.Request) {
		u, err := s.col.SystemdUnits()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, u)
	}))
	mux.HandleFunc("POST /api/services/systemd/{unit}/{action}", a(func(w http.ResponseWriter, r *http.Request) {
		out, err := s.col.SystemdAction(r.PathValue("unit"), r.PathValue("action"))
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true, "state": out})
	}))
	// Unit creation. Preview and create take the same spec so what the panel
	// showed is exactly what gets written.
	mux.HandleFunc("POST /api/services/systemd/preview", a(func(w http.ResponseWriter, r *http.Request) {
		var spec shared.SystemdUnitSpec
		if err := json.NewDecoder(r.Body).Decode(&spec); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		preview, err := s.col.PreviewSystemdUnit(spec)
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, preview)
	}))
	mux.HandleFunc("POST /api/services/systemd", a(func(w http.ResponseWriter, r *http.Request) {
		var spec shared.SystemdUnitSpec
		if err := json.NewDecoder(r.Body).Decode(&spec); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		created, err := s.col.CreateSystemdUnit(spec)
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, created)
	}))
	mux.HandleFunc("DELETE /api/services/systemd/{unit}", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.col.DeleteSystemdUnit(r.PathValue("unit")); err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("GET /api/services/systemd/{unit}/logs", a(func(w http.ResponseWriter, r *http.Request) {
		lines, _ := strconv.Atoi(r.URL.Query().Get("lines"))
		logs, err := s.col.SystemdLogs(r.PathValue("unit"), lines)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]string{"logs": logs})
	}))
	mux.HandleFunc("GET /api/services/screen", a(func(w http.ResponseWriter, r *http.Request) {
		sess, err := s.col.ScreenSessions()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, sess)
	}))
	mux.HandleFunc("POST /api/services/screen", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.ScreenStartRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		if err := s.col.ScreenStart(req); err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("POST /api/services/screen/{name}/stop", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.col.ScreenStop(r.PathValue("name")); err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("DELETE /api/services/screen/{name}", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.col.ScreenKill(r.PathValue("name")); err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("GET /api/services/screen/{name}/logs", a(func(w http.ResponseWriter, r *http.Request) {
		logs, err := s.col.ScreenLogs(r.PathValue("name"))
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]string{"logs": logs})
	}))

	// nohup jobs
	mux.HandleFunc("GET /api/services/nohup", a(func(w http.ResponseWriter, r *http.Request) {
		jobs, err := s.col.NohupJobs()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, jobs)
	}))
	mux.HandleFunc("POST /api/services/nohup", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.NohupStartRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		job, err := s.col.NohupStart(req)
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, job)
	}))
	mux.HandleFunc("DELETE /api/services/nohup/{name}", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.col.NohupStop(r.PathValue("name")); err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("GET /api/services/nohup/{name}/logs", a(func(w http.ResponseWriter, r *http.Request) {
		logs, err := s.col.NohupLogs(r.PathValue("name"))
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, map[string]string{"logs": logs})
	}))

	// filesystem browsing — backs the screen command picker
	mux.HandleFunc("GET /api/fs/list", a(func(w http.ResponseWriter, r *http.Request) {
		listing, err := s.col.ListDir(r.URL.Query().Get("path"))
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, listing)
	}))

	// file explorer
	mux.HandleFunc("GET /api/fs/dir", a(s.filesOn(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		listing, err := s.files.List(q.Get("path"), q.Get("hidden") == "1")
		fsOut(w, listing, err)
	})))
	mux.HandleFunc("GET /api/fs/search", a(s.filesOn(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		res, err := s.files.Search(r.Context(), q.Get("path"), q.Get("q"), q.Get("hidden") == "1")
		fsOut(w, res, err)
	})))
	mux.HandleFunc("GET /api/fs/read", a(s.filesOn(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		offset, _ := strconv.ParseInt(q.Get("offset"), 10, 64)
		limit, _ := strconv.ParseInt(q.Get("limit"), 10, 64)
		res, err := s.files.Read(q.Get("path"), offset, limit)
		fsOut(w, res, err)
	})))
	mux.HandleFunc("PUT /api/fs/write", a(s.filesOn(func(w http.ResponseWriter, r *http.Request) {
		var req shared.FSWriteRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "invalid body")
			return
		}
		e, err := s.files.Write(req)
		fsOut(w, e, err)
	})))
	mux.HandleFunc("POST /api/fs/upload", a(s.filesOn(func(w http.ResponseWriter, r *http.Request) {
		var req shared.FSUploadRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "invalid body")
			return
		}
		res, err := s.files.Upload(req)
		if err != nil && res.Received > 0 {
			// Offset mismatch: say where to resume.
			jsonOut(w, fsStatus(err), map[string]any{"error": err.Error(), "received": res.Received})
			return
		}
		fsOut(w, res, err)
	})))
	mux.HandleFunc("POST /api/fs/mkdir", a(s.filesOn(func(w http.ResponseWriter, r *http.Request) {
		var req shared.FSPathRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "invalid body")
			return
		}
		e, err := s.files.Mkdir(req.Path)
		fsOut(w, e, err)
	})))
	mux.HandleFunc("POST /api/fs/rename", a(s.filesOn(func(w http.ResponseWriter, r *http.Request) {
		var req shared.FSRenameRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "invalid body")
			return
		}
		e, err := s.files.Rename(req)
		fsOut(w, e, err)
	})))
	mux.HandleFunc("POST /api/fs/delete", a(s.filesOn(func(w http.ResponseWriter, r *http.Request) {
		var req shared.FSPathRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "invalid body")
			return
		}
		fsOut(w, map[string]bool{"ok": true}, s.files.Delete(req))
	})))

	// reverse proxy
	mux.HandleFunc("GET /api/proxy", a(func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, s.proxy.State())
	}))
	mux.HandleFunc("POST /api/proxy/sites", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.ProxySiteRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.Domain == "" || req.Upstream == "" {
			jsonErr(w, 400, "domain and upstream are required")
			return
		}
		site, err := s.proxy.AddSite(req)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, site)
	}))
	mux.HandleFunc("PUT /api/proxy/sites/{id}", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.ProxySiteRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			jsonErr(w, 400, "bad json")
			return
		}
		site, err := s.proxy.UpdateSite(r.PathValue("id"), req)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, site)
	}))
	// Raw block editing. The id travels in the body because sites read out of
	// the Caddyfile carry a "caddyfile:<domain>" id, which has no business
	// being escaped through two hops of URL path.
	mux.HandleFunc("PUT /api/proxy/raw", a(func(w http.ResponseWriter, r *http.Request) {
		var req shared.ProxyRawRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.ID == "" {
			jsonErr(w, 400, "site id and raw config are required")
			return
		}
		site, err := s.proxy.UpdateSiteRaw(req.ID, req.Raw)
		if err != nil {
			jsonErr(w, 400, err.Error())
			return
		}
		jsonOut(w, 200, site)
	}))
	mux.HandleFunc("DELETE /api/proxy/sites/{id}", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.proxy.DeleteSite(r.PathValue("id")); err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("POST /api/proxy/reload", a(func(w http.ResponseWriter, r *http.Request) {
		if err := s.proxy.Reload(); err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]any{"ok": true})
	}))
	mux.HandleFunc("POST /api/proxy/validate", a(func(w http.ResponseWriter, r *http.Request) {
		jsonOut(w, 200, s.proxy.Validate())
	}))

	// ping (map links)
	mux.HandleFunc("GET /api/ping", a(func(w http.ResponseWriter, r *http.Request) {
		target := r.URL.Query().Get("target")
		if target == "" {
			jsonErr(w, 400, "target required")
			return
		}
		jsonOut(w, 200, s.col.Ping(target))
	}))

	// update / rollback
	mux.HandleFunc("POST /api/update", a(func(w http.ResponseWriter, r *http.Request) {
		// Optional {"tag": "..."} pins a specific GitHub release (Settings
		// version picker); empty body = the panel's default release.
		var req struct {
			Tag string `json:"tag"`
		}
		if r.Body != nil {
			b, _ := io.ReadAll(r.Body)
			if len(b) > 0 {
				_ = json.Unmarshal(b, &req)
			}
		}
		msg, err := s.upd.Update(req.Tag)
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]string{"result": msg})
	}))
	mux.HandleFunc("POST /api/rollback", a(func(w http.ResponseWriter, r *http.Request) {
		msg, err := s.upd.Rollback()
		if err != nil {
			jsonErr(w, 500, err.Error())
			return
		}
		jsonOut(w, 200, map[string]string{"result": msg})
	}))

	return mux
}

// Dispatch executes an agent API route locally (used by the outbound WebSocket
// tunnel). The backend never connects to the agent; commands arrive over WS.
func (s *APIServer) Dispatch(method, pathWithQuery string, body []byte) (int, []byte) {
	u, err := url.Parse(pathWithQuery)
	if err != nil {
		b, _ := json.Marshal(shared.APIError{Error: "bad path"})
		return http.StatusBadRequest, b
	}
	// Important: never pass a typed-nil *bytes.Reader to httptest.NewRequest.
	// bytes.NewReader(nil) is safe and yields a reader with length 0.
	bodyReader := bytes.NewReader(body)
	req := httptest.NewRequest(method, u.Path, bodyReader)
	if u.RawQuery != "" {
		req.URL.RawQuery = u.RawQuery
	}
	req.Header.Set("Authorization", "Bearer "+s.cfg.Token)
	rec := httptest.NewRecorder()
	s.Routes().ServeHTTP(rec, req)
	return rec.Code, rec.Body.Bytes()
}
