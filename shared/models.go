// Package shared contains DTOs and protocol types used by both the Beacle
// backend and the VPS agent. The Flutter app mirrors these shapes in Dart
// (app/lib/models). Field names are the wire contract - do not rename JSON
// tags without bumping ProtocolVersion.
package shared

import (
	"encoding/json"
	"time"
)

const ProtocolVersion = 1

// ---------------------------------------------------------------------------
// System metrics
// ---------------------------------------------------------------------------

type DiskUsage struct {
	Mount       string  `json:"mount"`
	Filesystem  string  `json:"filesystem"`
	TotalBytes  uint64  `json:"total_bytes"`
	UsedBytes   uint64  `json:"used_bytes"`
	UsedPercent float64 `json:"used_percent"`
	// FullAt is when the disk runs out at its recent rate of growth. Set by the
	// backend from recorded history, never by the agent; absent when the disk
	// is not filling or would take more than a month.
	FullAt *time.Time `json:"full_at,omitempty"`
}

type NetworkStats struct {
	Interface string `json:"interface"`
	RxBytes   uint64 `json:"rx_bytes"`
	TxBytes   uint64 `json:"tx_bytes"`
	RxPerSec  uint64 `json:"rx_per_sec"`
	TxPerSec  uint64 `json:"tx_per_sec"`
}

// MetricSample is one point in a VPS's recorded history. Deliberately small:
// this is written once a minute per server and kept for weeks, so it holds the
// handful of numbers a chart needs rather than a whole snapshot.
type MetricSample struct {
	At     time.Time `json:"at"`
	CPU    float64   `json:"cpu"`
	Mem    float64   `json:"mem"`
	Disk   float64   `json:"disk"`
	RxPerS uint64    `json:"rx"`
	TxPerS uint64    `json:"tx"`
	Load1  float64   `json:"load1"`
	// Mounts is the used percent of every disk, keyed by mount point. Disk
	// above is only the fullest one, which can switch between mounts and so
	// cannot tell how fast any one of them is filling.
	Mounts map[string]float64 `json:"mounts,omitempty"`
	// Plugins is SystemMetrics.Plugins at that moment.
	Plugins map[string]float64 `json:"plugins,omitempty"`
}

// SpikeRecord is what a machine was running when a metric jumped.
//
// The question this answers is asked the morning after: the CPU chart shows a
// wall at four a.m. and there is no longer any way to find out what caused it,
// because `ps` only ever tells you about now. So the agent keeps the answer at
// the moment it can still see it.
//
// Recorded on departure from the machine's own baseline rather than a fixed
// threshold. A box that idles at 5% and jumps to 30% has done something; a
// build server at a steady 60% has not.
type SpikeRecord struct {
	At time.Time `json:"at"`
	// Metric is "cpu", "mem" or "net".
	Metric string `json:"metric"`
	// Value at the moment of the spike, and the baseline it departed from, so
	// the panel can say "30%, usually 8%" rather than a bare number.
	Value    float64 `json:"value"`
	Baseline float64 `json:"baseline"`
	// Top processes by the metric that spiked, biggest first. A handful: this
	// is evidence, not an inventory, and the file is kept for a fortnight.
	Top []SpikeProcess `json:"top"`
}

// SpikeProcess is one process as it was during a spike. Deliberately smaller
// than ProcessInfo — a stored record does not need the fields a live table
// shows, and this one is written to disk on every incident.
type SpikeProcess struct {
	PID        int     `json:"pid"`
	Name       string  `json:"name"`
	User       string  `json:"user,omitempty"`
	CPUPercent float64 `json:"cpu"`
	MemPercent float64 `json:"mem"`
	Command    string  `json:"cmd,omitempty"`
}

// A stretch with no samples is how an outage is recorded: nothing was written
// because nothing was running. The panel reads a gap wider than a couple of
// intervals as downtime rather than as missing data, which means no flag has to
// be kept in step with reality.
//
// For that reading to be true, a gap must only ever mean the *server* was gone.
// It used to also mean the panel was closed — samples are recorded by the
// backend on the desktop, so shutting the laptop drew an outage across every
// server that was in fact running fine. Agents now keep their own samples while
// they cannot reach the panel and hand them over on reconnect (AgentWSBackfill),
// so the gap once again means what the chart claims it means.

type SystemMetrics struct {
	Hostname   string  `json:"hostname"`
	OS         string  `json:"os"`
	Kernel     string  `json:"kernel"`
	Arch       string  `json:"arch"`
	CPUPercent float64 `json:"cpu_percent"`
	CPUCores   int     `json:"cpu_cores"`
	CPUModel   string  `json:"cpu_model"`
	// CPUPerCore is per-logical-CPU usage (0–100), same order as /proc/stat cpuN.
	CPUPerCore []float64 `json:"cpu_per_core,omitempty"`
	// MemUsedBytes / MemPercent: app usage (MemTotal − MemAvailable). Cache is reclaimable.
	MemTotalBytes uint64  `json:"mem_total_bytes"`
	MemUsedBytes  uint64  `json:"mem_used_bytes"`
	MemPercent    float64 `json:"mem_percent"`
	// MemCachedBytes: Buffers + Cached from /proc/meminfo.
	MemCachedBytes uint64 `json:"mem_cached_bytes"`
	// MemUsedCachedBytes / MemPercentCached: MemTotal − MemFree (includes buffers/cache).
	MemUsedCachedBytes uint64         `json:"mem_used_cached_bytes"`
	MemPercentCached   float64        `json:"mem_percent_cached"`
	SwapTotal          uint64         `json:"swap_total_bytes"`
	SwapUsed           uint64         `json:"swap_used_bytes"`
	Disks              []DiskUsage    `json:"disks"`
	UptimeSeconds      uint64         `json:"uptime_seconds"`
	Load1              float64        `json:"load1"`
	Load5              float64        `json:"load5"`
	Load15             float64        `json:"load15"`
	Network            []NetworkStats `json:"network"`
	CollectedAt        time.Time      `json:"collected_at"`
	// Plugins is every plugin metric, keyed "<plugin>.<metric>".
	Plugins      map[string]float64 `json:"plugins,omitempty"`
	PluginStatus []PluginStatus     `json:"plugin_status,omitempty"`
}

// PluginStatus is how one plugin is doing on one agent.
type PluginStatus struct {
	ID      string `json:"id"`
	Version string `json:"version"`
	Error   string `json:"error,omitempty"` // empty while it runs
}

// PluginBundle is the agent part of a plugin, pushed by the backend to
// POST /api/plugins/sync as the complete list the agent should run.
type PluginBundle struct {
	ID       string          `json:"id"`
	Version  string          `json:"version"`
	SHA256   string          `json:"sha256"` // of manifest + agent_lua + config, to skip unchanged ones
	Manifest json.RawMessage `json:"manifest"`
	AgentLua string          `json:"agent_lua"`
	// Config is the plugin's settings, defaults filled in, secrets left out.
	Config map[string]any `json:"config,omitempty"`
}

// PluginCall runs a handler registered with beacle.on in a plugin's agent
// part (POST /api/plugins/call).
type PluginCall struct {
	ID     string `json:"id"`
	Action string `json:"action"`
	Args   any    `json:"args,omitempty"`
}

type ProcessInfo struct {
	PID        int     `json:"pid"`
	Name       string  `json:"name"`
	User       string  `json:"user"`
	CPUPercent float64 `json:"cpu_percent"`
	MemPercent float64 `json:"mem_percent"`
	MemBytes   uint64  `json:"mem_bytes"`
	Command    string  `json:"command"`
	State      string  `json:"state"`
}

// PortInfo answers "who is using this port".
type PortInfo struct {
	Port        int    `json:"port"`
	Protocol    string `json:"protocol"` // tcp | udp
	ListenAddr  string `json:"listen_addr"`
	PID         int    `json:"pid"`
	ProcessName string `json:"process_name"`
	CommandLine string `json:"command_line"`
	// Healthy is true when an HTTP/TCP probe of the port succeeds.
	Healthy      bool   `json:"healthy"`
	HealthDetail string `json:"health_detail"`
}

// ---------------------------------------------------------------------------
// Docker
// ---------------------------------------------------------------------------

type ContainerPort struct {
	PrivatePort int    `json:"private_port"`
	PublicPort  int    `json:"public_port"`
	Protocol    string `json:"protocol"`
	IP          string `json:"ip"`
}

type ContainerInfo struct {
	ID             string          `json:"id"`
	Name           string          `json:"name"`
	Image          string          `json:"image"`
	State          string          `json:"state"`  // running | exited | restarting | paused | dead | created
	Status         string          `json:"status"` // human readable, e.g. "Up 3 hours"
	CreatedAt      time.Time       `json:"created_at"`
	Ports          []ContainerPort `json:"ports"`
	ComposeProject string          `json:"compose_project"`
	ComposeService string          `json:"compose_service"`
	RestartCount   int             `json:"restart_count"`
	ExitCode       int             `json:"exit_code"`
}

type ContainerStats struct {
	ID          string  `json:"id"`
	Name        string  `json:"name"`
	CPUPercent  float64 `json:"cpu_percent"`
	MemUsage    uint64  `json:"mem_usage_bytes"`
	MemLimit    uint64  `json:"mem_limit_bytes"`
	MemPercent  float64 `json:"mem_percent"`
	NetRxBytes  uint64  `json:"net_rx_bytes"`
	NetTxBytes  uint64  `json:"net_tx_bytes"`
	BlockRead   uint64  `json:"block_read_bytes"`
	BlockWrite  uint64  `json:"block_write_bytes"`
	PIDs        int     `json:"pids"`
	CollectedAt string  `json:"collected_at"`
}

type ImageInfo struct {
	ID        string   `json:"id"`
	Tags      []string `json:"tags"`
	SizeBytes uint64   `json:"size_bytes"`
	CreatedAt int64    `json:"created_at"`
}

type ComposeProject struct {
	Name       string   `json:"name"`
	WorkingDir string   `json:"working_dir"`
	ConfigFile string   `json:"config_file"`
	Services   []string `json:"services"`
	Running    int      `json:"running"`
	Total      int      `json:"total"`
}

type DockerVolume struct {
	Name       string `json:"name"`
	Driver     string `json:"driver"`
	Mountpoint string `json:"mountpoint"`
	Scope      string `json:"scope"`
	CreatedAt  string `json:"created_at"`
}

type DockerNetwork struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Driver     string `json:"driver"`
	Scope      string `json:"scope"`
	Containers int    `json:"containers"`
}

type DockerState struct {
	Available  bool             `json:"available"`
	Error      string           `json:"error,omitempty"`
	Version    string           `json:"version"`
	Containers []ContainerInfo  `json:"containers"`
	Stats      []ContainerStats `json:"stats"`
	Images     []ImageInfo      `json:"images"`
	Compose    []ComposeProject `json:"compose"`
	Volumes    []DockerVolume   `json:"volumes"`
	Networks   []DockerNetwork  `json:"networks"`
}

// DockerExecRequest runs a one-shot command inside a container, like
// `docker exec <name> sh -c "<command>"`. No TTY, no interactivity — for the
// 90% of cases where you just want to read a file or run a migration.
type DockerExecRequest struct {
	Command string `json:"command"`
}

// ShellCommandStatus is kept on the agent while the panel reconnects.
type ShellCommandStatus struct {
	Running   bool   `json:"running"`
	Output    string `json:"output,omitempty"`
	ExitCode  *int   `json:"exit_code,omitempty"`
	Truncated bool   `json:"truncated,omitempty"`
	Error     string `json:"error,omitempty"`
}

// DockerExecResult carries the combined stdout/stderr of the command.
type DockerExecResult struct {
	Output    string `json:"output"`
	ExitCode  int    `json:"exit_code"`
	Truncated bool   `json:"truncated,omitempty"`
}

// ComposeActionResult carries the combined output of a compose CLI invocation.
type ComposeActionResult struct {
	Output string `json:"output"`
}

// DockerPruneRequest selects what `docker system prune`-style cleanup removes.
// Each scope defaults to false: the panel must ask explicitly, because
// volumes in particular are data loss by design.
type DockerPruneRequest struct {
	Images  bool `json:"images"`
	Volumes bool `json:"volumes"`
	Builder bool `json:"builder"`
}

// DockerPruneResult says what the cleanup actually reclaimed.
type DockerPruneResult struct {
	ImagesDeleted  int    `json:"images_deleted"`
	VolumesDeleted int    `json:"volumes_deleted"`
	SpaceReclaimed uint64 `json:"space_reclaimed_bytes"`
	Output         string `json:"output,omitempty"`
}

// DockerPrunePreview estimates reclaimable space before anything is removed,
// so the panel can show "this frees ~2.3 GB" on the confirmation dialog.
type DockerPrunePreview struct {
	DanglingImages     int    `json:"dangling_images"`
	DanglingBytes      uint64 `json:"dangling_bytes"`
	UnusedVolumes      int    `json:"unused_volumes"`
	UnusedVolumesBytes uint64 `json:"unused_volumes_bytes"`
}

// KillProcessRequest asks the agent to signal a process. Signal is "term"
// (SIGTERM, ask nicely) or "kill" (SIGKILL, no asking).
type KillProcessRequest struct {
	Signal string `json:"signal"`
}

// SystemLogFile is one readable system log. The panel only ever sends the ID
// back — paths never cross the wire from client to agent, so there is no
// path traversal to defend against.
type SystemLogFile struct {
	ID    string `json:"id"`    // e.g. "syslog", "nginx-access"
	Label string `json:"label"` // human name for the picker
	Path  string `json:"path"`  // resolved source (file path or "dmesg")
}

// OSPackage is one upgradable system package.
type OSPackage struct {
	Name     string `json:"name"`
	Current  string `json:"current"`
	Latest   string `json:"latest"`
	Security bool   `json:"security"`
	// Held: apt lists it as upgradable but an upgrade would not install it
	// (a phased Ubuntu rollout, or it needs a package removed). Not counted
	// as pending — upgrading again would not change anything.
	Held bool `json:"held,omitempty"`
}

// OSUpdates is the pending system update state of a host.
type OSUpdates struct {
	Manager       string      `json:"manager"` // "apt" | "dnf" | "" when none found
	Packages      []OSPackage `json:"packages"`
	SecurityCount int         `json:"security_count"`
	RebootRequired bool       `json:"reboot_required"`
	CheckedAt     string      `json:"checked_at"`
}

// OSUpdateJob tracks a background `upgrade -y` run.
type OSUpdateJob struct {
	Running   bool   `json:"running"`
	StartedAt string `json:"started_at,omitempty"`
	FinishedAt string `json:"finished_at,omitempty"`
	ExitCode  int    `json:"exit_code"`
	Output    string `json:"output,omitempty"` // tail of the run
}

// CronEntry is one scheduled job. Entries with Source == "crontab" live in
// root's crontab and are editable; "cron.d/<file>" and "/etc/crontab" rows
// are shown read-only so foreign tooling (certbot, apt) is never clobbered.
type CronEntry struct {
	ID       string `json:"id"` // "crontab:<n>" ordinal, stable until next mutation
	Source   string `json:"source"`
	Minute   string `json:"minute"`
	Hour     string `json:"hour"`
	DayMonth string `json:"day_month"`
	Month    string `json:"month"`
	DayWeek  string `json:"day_week"`
	User     string `json:"user,omitempty"` // cron.d rows only
	Command  string `json:"command"`
	Editable bool   `json:"editable"`
}

// SystemdTimer is one row of `systemctl list-timers`.
type SystemdTimer struct {
	Unit   string `json:"unit"`
	Active string `json:"active"`
	Next   string `json:"next"`
	Last   string `json:"last"`
}

// CronState bundles every scheduled thing on the host.
type CronState struct {
	Entries       []CronEntry    `json:"entries"`
	Timers        []SystemdTimer `json:"timers"`
	CronAvailable bool           `json:"cron_available"`
}

// CronEntrySpec is the editable shape of a crontab row.
type CronEntrySpec struct {
	Minute   string `json:"minute"`
	Hour     string `json:"hour"`
	DayMonth string `json:"day_month"`
	Month    string `json:"month"`
	DayWeek  string `json:"day_week"`
	Command  string `json:"command"`
}

// FirewallRule is one input rule in the active backend's native terms. The
// panel only sends IDs and specs — never raw commands.
type FirewallRule struct {
	ID        string `json:"id"`
	Action    string `json:"action"` // "allow" | "deny" | "other"
	Proto     string `json:"proto"`  // "tcp" | "udp" | "any"
	Port      string `json:"port"`   // "80", "8000:8010", "" when the rule is not port-scoped
	Source    string `json:"source"` // CIDR/IP or "" for anywhere
	Comment   string `json:"comment,omitempty"`
	Raw       string `json:"raw"` // backend-native line, for display
	Protected bool   `json:"protected"` // guard: deleting needs force, the panel confirms twice
}

// FirewallStatus is the whole input-filtering picture of a host.
type FirewallStatus struct {
	Backend         string         `json:"backend"` // "ufw" | "firewalld" | "iptables" | "nftables" | "none"
	BackendDetail   string         `json:"backend_detail,omitempty"` // e.g. zone, or which nft table
	Enabled         bool           `json:"enabled"`
	DefaultIncoming string         `json:"default_incoming,omitempty"` // "allow" | "deny" | ""
	Note            string         `json:"note,omitempty"`             // caveats, e.g. no persistence
	Editable        bool           `json:"editable"`                   // false for nftables/none
	Rules           []FirewallRule `json:"rules"`
	ProtectedPorts  []int          `json:"protected_ports"` // ssh + agent ports the guard defends
	OpenPorts       []PortInfo     `json:"open_ports"`      // listeners, so allows match reality
}

// FirewallRuleSpec is a rule the panel wants added.
type FirewallRuleSpec struct {
	Action  string `json:"action"` // "allow" | "deny"
	Proto   string `json:"proto"`  // "tcp" | "udp"
	Port    string `json:"port"`   // "80" or "8000-8010"/"8000:8010"; "" only with Source on deny
	Source  string `json:"source,omitempty"` // optional CIDR/IP restriction
	Comment string `json:"comment,omitempty"`
}

// FirewallDryRun previews the native commands a mutation would run.
type FirewallDryRun struct {
	Commands []string `json:"commands"`
	Warning  string   `json:"warning,omitempty"`
}

// FirewallMutation is the result of allow/deny/delete.
type FirewallMutation struct {
	OK      bool          `json:"ok"`
	Rule    *FirewallRule `json:"rule,omitempty"`
	Warning string        `json:"warning,omitempty"`
}

// FirewallDeleteRequest carries the rule ID plus the explicit override the
// guard demands for protected allows.
type FirewallDeleteRequest struct {
	ID    string `json:"id"`
	Force bool   `json:"force"`
}

// FirewallDryRunRequest previews allow/deny/delete without changing anything.
type FirewallDryRunRequest struct {
	Action string            `json:"action"` // "allow" | "deny" | "delete"
	Spec   *FirewallRuleSpec `json:"spec,omitempty"` // allow/deny
	ID     string            `json:"id,omitempty"`   // delete
}

// TempLoginRequest asks the agent for a throwaway SSH account, so a person
// can use their own SSH client without being handed root's credentials.
type TempLoginRequest struct {
	Minutes int  `json:"minutes"`
	Sudo    bool `json:"sudo"`
}

// TempLogin is one throwaway SSH account. The agent deletes it, its home and
// its processes at ExpiresAt.
type TempLogin struct {
	User      string    `json:"user"`
	Password  string    `json:"password,omitempty"` // only in the answer that created it
	Sudo      bool      `json:"sudo"`
	Port      int       `json:"port"`
	ExpiresAt time.Time `json:"expires_at"`
	// Warning: sshd settings that may still refuse the login (AllowUsers,
	// no Include of sshd_config.d). Empty when sshd will take the password.
	Warning string `json:"warning,omitempty"`
}

// RebootRequest asks the agent to reboot, optionally snapshotting sessions.
type RebootRequest struct {
	Restore bool `json:"restore"`
}

// RebootResult confirms the reboot was scheduled.
type RebootResult struct {
	OK            bool `json:"ok"`
	ScreensQueued int  `json:"screens_queued"`
	NohupQueued   int  `json:"nohup_queued"`
}

// ScreenRestoreSpec is one screen session frozen into the restore manifest.
type ScreenRestoreSpec struct {
	Name    string `json:"name"`
	Command string `json:"command"` // shell line rebuilt from the payload's argv; "" = idle
	Dir     string `json:"dir"`
	Idle    bool   `json:"idle"`
}

// RestoreManifest is written at reboot time and consumed at agent boot.
type RestoreManifest struct {
	Screens   []ScreenRestoreSpec `json:"screens"`
	Nohup     []string            `json:"nohup"`
	CreatedAt string              `json:"created_at"`
}

// RestoreItemResult is the per-session outcome of a boot restore.
type RestoreItemResult struct {
	Name  string `json:"name"`
	OK    bool   `json:"ok"`
	Error string `json:"error,omitempty"`
}

// RestoreResult is the last boot restore (or {restored:false} when none ran).
type RestoreResult struct {
	Restored   bool                `json:"restored"`
	RestoredAt string              `json:"restored_at,omitempty"`
	Screens    []RestoreItemResult `json:"screens"`
	Nohup      []RestoreItemResult `json:"nohup"`
}

// ---------------------------------------------------------------------------
// Services (systemd + screen)
// ---------------------------------------------------------------------------

type SystemdUnit struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	LoadState   string `json:"load_state"`
	ActiveState string `json:"active_state"` // active | inactive | failed | activating
	SubState    string `json:"sub_state"`    // running | dead | exited | ...
	Enabled     string `json:"enabled"`
	// MainPID lets the panel join a unit to its process, which is the only way
	// a service can show CPU and memory next to a raw process. 0 when the unit
	// is not running or systemd does not report one.
	MainPID int `json:"main_pid,omitempty"`
}

type ScreenSession struct {
	PID      int    `json:"pid"`
	Name     string `json:"name"`
	Attached bool   `json:"attached"`
	Created  string `json:"created"`
	// Running reports whether a payload is executing inside the session, as
	// opposed to an idle shell. The UI keys Start/Stop off this: you cannot
	// launch a second script into a busy session, or stop an empty one.
	Running bool `json:"running"`
	// Command is the process found inside the session, e.g. "python3 main.py".
	Command string `json:"command,omitempty"`
	// ChildPID is the process running inside the session (0 when idle).
	ChildPID int `json:"child_pid,omitempty"`
}

// FSEntry is one item of a remote directory listing, used by the picker that
// builds a screen command and by the file explorer (which also fills the
// optional fields).
type FSEntry struct {
	Name  string `json:"name"`
	Path  string `json:"path"`
	IsDir bool   `json:"is_dir"`
	Size  uint64 `json:"size"`
	Mode  string `json:"mode"`

	ModTime time.Time `json:"mtime,omitempty"`
	Owner   string    `json:"owner,omitempty"`
	// Link is the target when the entry is a symlink; IsDir then describes
	// what it points at.
	Link string `json:"link,omitempty"`
	// Version changes whenever the file does. The editor sends it back on
	// save so a file changed on the server in the meantime is not clobbered.
	Version string `json:"version,omitempty"`
}

// FSSearchMatch is one matching line from a text file.
type FSSearchMatch struct {
	Path    string `json:"path"`
	Line    int    `json:"line"`
	Preview string `json:"preview"`
}

type FSSearchResponse struct {
	Matches []FSSearchMatch `json:"matches"`
	Partial bool            `json:"partial"`
}

// FSReadResponse is one chunk of a file. Data is base64 because command
// bodies travel as JSON.
type FSReadResponse struct {
	Path    string `json:"path"`
	Size    int64  `json:"size"`
	Version string `json:"version"`
	Offset  int64  `json:"offset"`
	Data    string `json:"data"`
	EOF     bool   `json:"eof"`
	// Binary is a guess from the start of the file (NUL bytes or invalid
	// UTF-8), set only for chunks read from offset 0.
	Binary bool `json:"binary,omitempty"`
}

// FSWriteRequest replaces a text file. An empty Version means "create, and
// fail if it already exists".
type FSWriteRequest struct {
	Path    string `json:"path"`
	Content string `json:"content"`
	Version string `json:"version,omitempty"`
}

// FSUploadRequest appends one base64 chunk to an upload. Chunks go to a
// side file and only Final moves it into place, so a dropped upload never
// leaves a half-written file under the real name.
type FSUploadRequest struct {
	Path      string `json:"path"`
	Offset    int64  `json:"offset"`
	Data      string `json:"data"`
	Final     bool   `json:"final,omitempty"`
	Overwrite bool   `json:"overwrite,omitempty"`
}

type FSUploadResponse struct {
	Received int64    `json:"received"`
	Entry    *FSEntry `json:"entry,omitempty"` // set once Final lands
}

type FSPathRequest struct {
	Path string `json:"path"`
	// Recursive allows deleting a non-empty directory.
	Recursive bool `json:"recursive,omitempty"`
}

type FSRenameRequest struct {
	From      string `json:"from"`
	To        string `json:"to"`
	Overwrite bool   `json:"overwrite,omitempty"`
}

// FSListing is the answer to "what is in this directory".
type FSListing struct {
	Path    string    `json:"path"`
	Parent  string    `json:"parent"`
	Entries []FSEntry `json:"entries"`
}

// ScreenStartRequest launches Command inside a screen session named Name,
// after changing into Dir.
type ScreenStartRequest struct {
	Name    string `json:"name"`
	Dir     string `json:"dir"`
	Command string `json:"command"`
}

// NohupJob is a command started detached from the panel. screen keeps a
// terminal you can reattach to; nohup does not, so the agent has to remember
// the job itself or there would be no way to find it again, let alone stop it.
type NohupJob struct {
	Name    string `json:"name"`
	PID     int    `json:"pid"`
	Command string `json:"command"`
	Dir     string `json:"dir"`
	LogFile string `json:"log_file"`
	Started string `json:"started"`
	Running bool   `json:"running"`

	// Which process PID was: the boot it started in and its start time in
	// clock ticks after boot. A PID is reused once its process exits, so the
	// agent signals PID only while both still match. Empty in records
	// written before 2.1.
	BootID     string `json:"boot_id,omitempty"`
	StartTicks uint64 `json:"start_ticks,omitempty"`
}

type NohupStartRequest struct {
	Name    string `json:"name"`
	Dir     string `json:"dir"`
	Command string `json:"command"`
}

// SystemdUnitSpec describes a service to create. The agent renders it into a
// unit file — the panel never sends unit text, so there is exactly one place
// that decides what a Beacle-made unit looks like.
type SystemdUnitSpec struct {
	// Name without the .service suffix.
	Name        string `json:"name"`
	Description string `json:"description"`
	// ExecStart is the command line, as typed.
	ExecStart  string            `json:"exec_start"`
	WorkingDir string            `json:"working_dir,omitempty"`
	User       string            `json:"user,omitempty"`
	Restart    string            `json:"restart,omitempty"` // always | on-failure | no
	RestartSec int               `json:"restart_sec,omitempty"`
	Env        map[string]string `json:"env,omitempty"`
	After      string            `json:"after,omitempty"`

	// EnableAtBoot writes the wants symlink; StartNow starts it immediately.
	// Separate because "survives a reboot" and "running right now" are
	// different promises and people want them independently.
	EnableAtBoot bool `json:"enable_at_boot"`
	StartNow     bool `json:"start_now"`

	// Overwrite allows replacing a unit that already exists. Refused by
	// default: silently rewriting a unit somebody else installed is how a
	// server stops booting.
	Overwrite bool `json:"overwrite,omitempty"`
}

// SystemdUnitPreview is the rendered file plus whatever systemd said about it,
// so the panel can show exactly what would be written before anything is.
type SystemdUnitPreview struct {
	Path  string `json:"path"`
	Unit  string `json:"unit"`
	Valid bool   `json:"valid"`
	// Output is systemd-analyze's verdict, shown verbatim rather than
	// summarised — its wording is the useful part.
	Output string `json:"output,omitempty"`
	Exists bool   `json:"exists"`
}

type ServicesState struct {
	Systemd []SystemdUnit   `json:"systemd"`
	Screen  []ScreenSession `json:"screen"`
}

// ---------------------------------------------------------------------------
// Reverse proxy
// ---------------------------------------------------------------------------

type ProxyProviderKind string

const (
	ProxyProviderCaddy ProxyProviderKind = "caddy"
	ProxyProviderNPM   ProxyProviderKind = "npm" // Nginx Proxy Manager
	ProxyProviderNone  ProxyProviderKind = "none"
)

type SSLStatus string

const (
	SSLActive   SSLStatus = "active"
	SSLPending  SSLStatus = "pending"
	SSLError    SSLStatus = "error"
	SSLDisabled SSLStatus = "disabled"
)

type ProxySite struct {
	ID       string            `json:"id"`
	Domain   string            `json:"domain"`
	Upstream string            `json:"upstream"` // e.g. localhost:3000
	SSL      SSLStatus         `json:"ssl"`
	Enabled  bool              `json:"enabled"`
	Provider ProxyProviderKind `json:"provider"`

	// --- optional per-site behaviour, all rendered into the Caddy site file ---

	// UpstreamPort is the local port parsed out of Upstream, so the UI can say
	// whether anything is actually listening behind this domain.
	UpstreamPort int `json:"upstream_port,omitempty"`
	// PortInUse reports whether something listens on UpstreamPort right now.
	// A site pointing at a dead port is the most common reverse proxy mistake.
	PortInUse bool `json:"port_in_use"`
	// UpstreamHealthy is a live probe of the upstream, not just the listener.
	UpstreamHealthy bool `json:"upstream_healthy"`

	// CertNotAfter is when the certificate the proxy serves for this domain
	// expires, read by the agent over a local TLS handshake. Absent until the
	// first check, for plain-HTTP sites and from agents before 2.2.0.
	CertNotAfter *time.Time `json:"cert_not_after,omitempty"`
	// CertIssuer names who issued it ("Let's Encrypt", "ZeroSSL").
	CertIssuer string `json:"cert_issuer,omitempty"`
	// CertError says why the certificate could not be read.
	CertError string `json:"cert_error,omitempty"`

	// RedirectWWW adds a redirect from www.<domain> to <domain>.
	RedirectWWW bool `json:"redirect_www,omitempty"`
	// ForceHTTPS redirects plain HTTP to HTTPS (Caddy's default, explicit here).
	ForceHTTPS bool `json:"force_https,omitempty"`
	// WebSocket keeps connection headers intact for upgrade requests.
	WebSocket bool `json:"websocket,omitempty"`
	// GzipEncoding enables response compression.
	GzipEncoding bool `json:"gzip,omitempty"`
	// BasicAuthUser/Hash protect the site with HTTP basic auth. The hash is a
	// bcrypt string produced by `caddy hash-password`; the plaintext never
	// reaches the agent.
	BasicAuthUser string `json:"basic_auth_user,omitempty"`
	BasicAuthHash string `json:"basic_auth_hash,omitempty"`
	// AccessLog writes this site's requests to its own file.
	AccessLog bool `json:"access_log,omitempty"`
	// Headers are extra response headers, e.g. HSTS.
	Headers map[string]string `json:"headers,omitempty"`

	// --- provenance, for sites read out of a hand-written config ------------

	// Managed is true for sites Beacle owns (its own file in CaddyDir). False
	// means the site was parsed out of the main Caddyfile and is shown so the
	// list is complete.
	Managed bool `json:"managed"`
	// Editable is false when regenerating the block from the form would lose
	// something it cannot express — matchers, handle blocks, try_files,
	// multiple domains. Those sites are displayed, never rewritten.
	Editable bool `json:"editable"`
	// ReadOnlyReason explains that to the user instead of a disabled button.
	ReadOnlyReason string `json:"read_only_reason,omitempty"`
	// Domains lists every address on the block ("a.com, www.a.com").
	Domains []string `json:"domains,omitempty"`
	// Kind is proxy | static | mixed | other.
	Kind string `json:"kind,omitempty"`
	// TLSMode is auto | internal | custom | none.
	TLSMode string `json:"tls_mode,omitempty"`
	// SourceFile is where the block lives, e.g. /etc/caddy/Caddyfile.
	SourceFile string `json:"source_file,omitempty"`
	// RawConfig is the block verbatim, so the panel can show exactly what is
	// deployed without pretending to understand it.
	RawConfig string `json:"raw_config,omitempty"`
	// RawEdited marks a site whose block was written by hand in the raw editor.
	// Its file is the source of truth, not the fields above — the form must not
	// quietly regenerate it from them.
	RawEdited bool `json:"raw_edited,omitempty"`

	// Extra carries provider specific settings (NPM's block-exploits, etc).
	Extra map[string]string `json:"extra,omitempty"`
}

type ProxyState struct {
	Provider  ProxyProviderKind `json:"provider"`
	Running   bool              `json:"running"`
	Version   string            `json:"version"`
	Sites     []ProxySite       `json:"sites"`
	LastError string            `json:"last_error,omitempty"`
}

type ProxySiteRequest struct {
	Domain    string            `json:"domain"`
	Upstream  string            `json:"upstream"`
	EnableSSL bool              `json:"enable_ssl"`
	Extra     map[string]string `json:"extra,omitempty"`

	RedirectWWW   bool              `json:"redirect_www,omitempty"`
	ForceHTTPS    bool              `json:"force_https,omitempty"`
	WebSocket     bool              `json:"websocket,omitempty"`
	GzipEncoding  bool              `json:"gzip,omitempty"`
	BasicAuthUser string            `json:"basic_auth_user,omitempty"`
	BasicAuthHash string            `json:"basic_auth_hash,omitempty"`
	AccessLog     bool              `json:"access_log,omitempty"`
	Headers       map[string]string `json:"headers,omitempty"`
}

// ProxyRawRequest carries one site block exactly as the user typed it. This is
// the escape hatch for config the form cannot model; the agent validates it
// with Caddy before it is allowed anywhere near the live file.
type ProxyRawRequest struct {
	ID  string `json:"id"`
	Raw string `json:"raw"`
}

type ProxyValidateResult struct {
	Valid  bool   `json:"valid"`
	Output string `json:"output"`
}

// ---------------------------------------------------------------------------
// Agent <-> Backend protocol
// ---------------------------------------------------------------------------

// RegisterRequest is sent by the agent on every startup. First-time agents
// send it without credentials; the backend then auto-creates the VPS entry
// and returns the assigned ID + token. Returning agents authenticate with
// their token (Authorization: Bearer).
type RegisterRequest struct {
	VPSID         string `json:"vps_id,omitempty"`
	Hostname      string `json:"hostname"`
	TailscaleName string `json:"tailscale_name"`
	TailscaleIP   string `json:"tailscale_ip"`
	// PublicIP is the VPS egress address (e.g. from ipify) used for map geolocation.
	PublicIP     string `json:"public_ip,omitempty"`
	// LanIP is the 192.168.x.x on a physical interface, reported so the panel
	// can show the home-LAN address of CGNAT servers. Empty everywhere else.
	LanIP        string `json:"lan_ip,omitempty"`
	AgentVersion string `json:"agent_version"`
	// AgentDigest is the sha256 of the running binary, in GitHub's
	// "sha256:<hex>" form so it compares directly with a release asset's
	// digest. Version numbers cannot answer "are these the same bytes" — a
	// rebuild published under the same tag keeps its version and changes its
	// contents, which is how agents sat two months stale while the panel
	// reported them current.
	AgentDigest string `json:"agent_digest,omitempty"`
	// Arch is the agent's GOARCH. The panel needs it to compare a server
	// against the right release asset: an arm64 box measured against the
	// amd64 asset's digest differs forever and asks to update after every
	// update.
	Arch      string `json:"arch,omitempty"`
	AgentPort int    `json:"agent_port"`
	OS        string `json:"os"`
}

type RegisterResponse struct {
	OK        string    `json:"ok"`
	VPSID     string    `json:"vps_id"`
	Token     string    `json:"token,omitempty"` // set on first registration
	PowerMode PowerMode `json:"power_mode,omitempty"`
}

type PingResult struct {
	Target     string  `json:"target"`
	LatencyMs  float64 `json:"latency_ms"`
	PacketLoss float64 `json:"packet_loss"` // 0..100
	Reachable  bool    `json:"reachable"`
}

// ---------------------------------------------------------------------------
// Agent ↔ Backend WebSocket tunnel (outbound from agent, CGNAT-safe)
// ---------------------------------------------------------------------------

// PowerMode is set by the backend; the agent owns all sync intervals per mode.
type PowerMode string

const (
	PowerModeActive PowerMode = "active"
	PowerModeEco    PowerMode = "eco"
	PowerModeSleep  PowerMode = "sleep"
)

type AgentWSMessageType string

const (
	AgentWSRegister        AgentWSMessageType = "register"
	AgentWSRegisterAck     AgentWSMessageType = "register_ack"
	AgentWSHeartbeat       AgentWSMessageType = "heartbeat"
	AgentWSMetrics         AgentWSMessageType = "metrics"
	AgentWSDockerSnapshot  AgentWSMessageType = "docker_snapshot"
	AgentWSSystemdSnapshot AgentWSMessageType = "systemd_snapshot"
	AgentWSPortsSnapshot   AgentWSMessageType = "ports_snapshot"
	AgentWSProxySnapshot   AgentWSMessageType = "proxy_snapshot"
	AgentWSBackfill        AgentWSMessageType = "backfill"
	AgentWSSpikes          AgentWSMessageType = "spikes"
	AgentWSAlert           AgentWSMessageType = "alert"
	AgentWSCommand         AgentWSMessageType = "command"
	AgentWSCommandResult   AgentWSMessageType = "command_result"
	AgentWSPowerMode       AgentWSMessageType = "power_mode"
	AgentWSRefresh         AgentWSMessageType = "refresh"
	AgentWSLogStream       AgentWSMessageType = "log_stream"
	AgentWSFileTransfer    AgentWSMessageType = "file_transfer"
	AgentWSTerminal        AgentWSMessageType = "terminal"
	AgentWSError           AgentWSMessageType = "error"
)

// AgentWSMessage is the envelope on GET /agent/ws. The agent maintains an
// outbound WebSocket; the backend pushes commands and receives snapshots/results
// on that single connection — no inbound connections to the agent.
// Terminal frame ops. Panel → agent: open, data (keystrokes), resize, close.
// Agent → panel: data (output), exit, error.
const (
	TermOpen   = "open"
	TermData   = "data"
	TermResize = "resize"
	TermClose  = "close"
	TermExit   = "exit"
	TermError  = "error"
)

// TerminalFrame is one message of an interactive shell session. Session is
// chosen by the panel; Data is base64 because a keystroke or a screen of
// output is arbitrary bytes, not necessarily valid UTF-8 at a frame edge.
type TerminalFrame struct {
	Session string `json:"session"`
	Op      string `json:"op"`
	Data    string `json:"data,omitempty"`
	Cols    int    `json:"cols,omitempty"`
	Rows    int    `json:"rows,omitempty"`
	Code    int    `json:"code,omitempty"`  // exit status for "exit"
	Error   string `json:"error,omitempty"` // for "error"
	// User is who the shell runs as, on "open". Empty is the agent's own
	// user (root), which is all agents before the picker know.
	User string `json:"user,omitempty"`
}

// TerminalUsers is who a shell can be opened as: root and the people's
// accounts (ubuntu, opc, ...). Main is the one a person would SSH in as.
type TerminalUsers struct {
	Users []string `json:"users"`
	Main  string   `json:"main,omitempty"`
}

type AgentWSMessage struct {
	Type     AgentWSMessageType `json:"type"`
	Mode     PowerMode          `json:"mode,omitempty"`
	VPSID    string             `json:"vps_id,omitempty"`
	AgentVer string             `json:"agent_version,omitempty"`

	Register    *RegisterRequest    `json:"register,omitempty"`
	RegisterAck *RegisterResponse   `json:"register_ack,omitempty"`
	Command     *AgentCommand       `json:"command,omitempty"`
	Result      *AgentCommandResult `json:"result,omitempty"`

	// Terminal carries one frame of an interactive shell, both ways.
	Terminal *TerminalFrame `json:"terminal,omitempty"`

	// Spikes carries process snapshots taken when a metric departed from what
	// the machine normally does. Delivered on reconnect and after the fact,
	// never as live state.
	Spikes []SpikeRecord `json:"spikes,omitempty"`

	// Backfill carries samples the agent recorded while the panel was away.
	// Oldest first, and always a closed set: the agent keeps them on disk until
	// this message is acknowledged.
	Backfill []MetricSample `json:"backfill,omitempty"`

	Metrics  *SystemMetrics `json:"metrics,omitempty"`
	Docker   *DockerState   `json:"docker,omitempty"`
	Services *ServicesState `json:"services,omitempty"`
	Ports    []PortInfo     `json:"ports,omitempty"`
	Proxy    *ProxyState    `json:"proxy,omitempty"`

	Error string `json:"error,omitempty"`
}

// AgentCommand is sent backend→agent over the existing WS connection.
type AgentCommand struct {
	RequestID string          `json:"request_id"`
	Method    string          `json:"method"`
	Path      string          `json:"path"` // e.g. /api/system/processes?lines=200
	Body      json.RawMessage `json:"body,omitempty"`
}

// AgentCommandResult is the agent's HTTP-equivalent response to a command.
type AgentCommandResult struct {
	RequestID  string          `json:"request_id"`
	StatusCode int             `json:"status_code"`
	Body       json.RawMessage `json:"body"`
}

// ---------------------------------------------------------------------------
// VPS registry (backend)
// ---------------------------------------------------------------------------

type VPSStatus string

const (
	VPSOnline   VPSStatus = "online"
	VPSOffline  VPSStatus = "offline"
	VPSHighLoad VPSStatus = "high_load"
	VPSPending  VPSStatus = "pending" // created, agent never connected
	// VPSAgentDown means the machine answers over Tailscale but the agent is
	// not reporting. That is a service to restart, not a server that died, and
	// the two call for completely different reactions at 3am.
	VPSAgentDown VPSStatus = "agent_down"
	// VPSRestarting is set when the user reboots through Beacle: the socket is
	// about to drop on purpose, so the offline watcher stays quiet instead of
	// crying outage. Cleared on reconnect, or expires into a normal offline.
	VPSRestarting VPSStatus = "restarting"
	// VPSPoweredOff is the same idea for a deliberate poweroff.
	VPSPoweredOff VPSStatus = "powered_off"
)

type VPS struct {
	ID            string    `json:"id"`
	Name          string    `json:"name"`
	Host          string    `json:"host"` // Tailscale IPv4, or the public IP on WireGuard
	TailscaleName string    `json:"tailscale_name"`
	PublicIP      string    `json:"public_ip,omitempty"`
	// LanIP is the 192.168.x.x the agent saw on its own NIC. Only home
	// (CGNAT) servers report one; datacenter boxes leave it empty.
	LanIP         string    `json:"lan_ip,omitempty"`
	// Transport is how the agent reaches the panel: TransportTailscale (also
	// when blank, for servers added before 2.0) or TransportWireGuard.
	Transport string `json:"transport,omitempty"`
	// WGEndpoint is the public ip:port the backend handshakes with. Kept apart
	// from PublicIP, which is whatever egress address the agent reports.
	WGEndpoint  string `json:"wg_endpoint,omitempty"`
	WGTunnelIP  string `json:"wg_tunnel_ip,omitempty"`
	WGPublicKey string `json:"wg_public_key,omitempty"`
	Latitude      float64   `json:"latitude"`
	Longitude     float64   `json:"longitude"`
	Location      string    `json:"location"`
	Weight        int       `json:"weight"`
	// Tags group servers across the panel (#prod, #db). Free-form, matched
	// case-insensitively by the UI filter.
	Tags   []string        `json:"tags,omitempty"`
	Status VPSStatus       `json:"status"`
	// Thresholds overrides the global alert thresholds for this server only.
	// Nil means "use globals"; a zero value inside means "global for this metric".
	Thresholds *VPSThresholds `json:"thresholds,omitempty"`
	AgentPort     int       `json:"agent_port"`
	AgentVer      string    `json:"agent_version"`
	// AgentDigest identifies the exact binary a server is running; see
	// RegisterRequest.
	AgentDigest string `json:"agent_digest,omitempty"`
	// Arch is the agent's GOARCH, so the panel compares against the release
	// asset built for this machine rather than whichever one it read first.
	Arch      string    `json:"arch,omitempty"`
	CreatedAt time.Time `json:"created_at"`
	LastSeen  time.Time `json:"last_seen"`
}

// CreateVPSRequest adds a server: from the Tailscale device list, or by public
// address when Transport is TransportWireGuard.
type CreateVPSRequest struct {
	Name          string `json:"name"`
	TailscaleName string `json:"tailscale_name"`
	TailscaleIP   string `json:"tailscale_ip"`
	Transport     string `json:"transport,omitempty"`
	PublicIP      string `json:"public_ip,omitempty"`
	WGPort        int    `json:"wg_port,omitempty"`
}

// IsWireGuard reports whether the agent talks to the panel over Beacle's own
// tunnel rather than Tailscale.
func (v *VPS) IsWireGuard() bool { return v.Transport == TransportWireGuard }

// VPSThresholds overrides global alert thresholds for one server. Each value
// is a percent (0-100); 0 or negative means "use the global threshold".
type VPSThresholds struct {
	CPUHigh  float64 `json:"cpu_high,omitempty"`
	MemHigh  float64 `json:"mem_high,omitempty"`
	DiskHigh float64 `json:"disk_high,omitempty"`
	// Plugins replaces a plugin metric's warn level, keyed "<plugin>.<metric>",
	// in the metric's own unit.
	Plugins map[string]float64 `json:"plugins,omitempty"`
}

// UpdateVPSRequest edits metadata of an auto-registered VPS (display name,
// map position, weight). VPS entries themselves are only ever created by
// agents registering - never manually from the UI.
type UpdateVPSRequest struct {
	Name      string  `json:"name"`
	Host      string  `json:"host"`
	Latitude  float64 `json:"latitude"`
	Longitude float64 `json:"longitude"`
	Location  string  `json:"location"`
	Weight    int     `json:"weight"`
	// Tags replaces the tag list when present (nil = leave alone).
	Tags *[]string `json:"tags,omitempty"`
	// Thresholds replaces the per-server overrides when present
	// (nil = leave alone).
	Thresholds *VPSThresholds `json:"thresholds,omitempty"`
}

// VPSLink is a user created connection between two VPSes shown on the map.
type VPSLink struct {
	ID         string    `json:"id"`
	FromVPSID  string    `json:"from_vps_id"`
	ToVPSID    string    `json:"to_vps_id"`
	LatencyMs  float64   `json:"latency_ms"`
	PacketLoss float64   `json:"packet_loss"`
	Status     string    `json:"status"` // ok | degraded | down | unknown
	CheckedAt  time.Time `json:"checked_at"`
}

// ---------------------------------------------------------------------------
// Alerts
// ---------------------------------------------------------------------------

type AlertSeverity string

const (
	SeverityInfo     AlertSeverity = "info"
	SeverityWarning  AlertSeverity = "warning"
	SeverityCritical AlertSeverity = "critical"
)

type AlertType string

const (
	AlertCPUHigh      AlertType = "cpu_high"
	AlertMemHigh      AlertType = "mem_high"
	AlertDiskHigh     AlertType = "disk_high"
	AlertServiceDown  AlertType = "service_down"
	AlertDockerCrash  AlertType = "docker_crash"
	AlertProxyError   AlertType = "proxy_error"
	// AlertCertExpiring: a proxied domain's certificate expires within
	// CertWarnDays (warning) or CertCritDays (critical), or already has.
	AlertCertExpiring AlertType = "cert_expiring"
	AlertAgentOffline AlertType = "agent_offline"
	// AlertAgentDown is raised when the host still answers on its Tailscale
	// address but the agent stopped reporting.
	AlertAgentDown AlertType = "agent_down"
	// AlertPluginMetric: a plugin metric reached the warn or crit level its
	// manifest declares. Key is "<plugin>.<metric>|warn" or "|crit".
	AlertPluginMetric AlertType = "plugin_metric"
	// AlertPlugin: raised by a plugin itself with beacle.alert.
	AlertPlugin AlertType = "plugin"
)

type Alert struct {
	ID       string        `json:"id"`
	VPSID    string        `json:"vps_id"`
	VPSName  string        `json:"vps_name"`
	Type     AlertType     `json:"type"`
	Severity AlertSeverity `json:"severity"`
	Message  string        `json:"message"`
	// Key distinguishes alerts of the same type on one VPS — a container id, a
	// unit name, a disk mount. Without it, one container recovering would
	// resolve the alert for another that is still down.
	Key       string    `json:"key,omitempty"`
	CreatedAt time.Time `json:"created_at"`
	Resolved  bool      `json:"resolved"`
}

// ---------------------------------------------------------------------------
// Action log
// ---------------------------------------------------------------------------

type ActionLog struct {
	ID        string    `json:"id"`
	VPSID     string    `json:"vps_id"`
	VPSName   string    `json:"vps_name"`
	Action    string    `json:"action"`
	Detail    string    `json:"detail"`
	OK        bool      `json:"ok"`
	CreatedAt time.Time `json:"created_at"`
}

// ---------------------------------------------------------------------------
// WebSocket envelope (backend -> UI)
// ---------------------------------------------------------------------------

type WSMessageType string

const (
	WSVPSUpdate  WSMessageType = "vps_update"  // payload: VPSSnapshot
	WSVPSList    WSMessageType = "vps_list"    // payload: []VPS
	WSAlert      WSMessageType = "alert"       // payload: Alert
	WSLinkUpdate WSMessageType = "link_update" // payload: VPSLink
	WSActionLog  WSMessageType = "action"      // payload: ActionLog
	WSLocalNet   WSMessageType = "local_net"   // payload: LocalNetStatus
	WSPlugins    WSMessageType = "plugins"     // no payload: GET /api/plugins again
	WSRejoin     WSMessageType = "rejoin"      // payload: agents waiting to be let back in
)

// LocalNetStatus is whether the computer running Beacle can reach the
// internet at all. While it cannot, every server looks gone at once, and the
// panel says so instead of raising an outage per server.
type LocalNetStatus struct {
	Online bool      `json:"online"`
	Since  time.Time `json:"since"`
}

type WSMessage struct {
	Type    WSMessageType `json:"type"`
	Payload any           `json:"payload"`
}

// VPSSnapshot is the aggregated live view of one VPS kept by the backend and
// streamed to the UI.
type VPSSnapshot struct {
	VPS      VPS           `json:"vps"`
	Metrics  SystemMetrics `json:"metrics"`
	Docker   DockerState   `json:"docker"`
	Services ServicesState `json:"services"`
	Proxy    ProxyState    `json:"proxy"`
	Ports    []PortInfo    `json:"ports,omitempty"`
	Updated  time.Time     `json:"updated"`
}

type APIError struct {
	Error string `json:"error"`
}
