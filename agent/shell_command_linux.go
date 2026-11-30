//go:build linux

package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"sync"
	"syscall"
	"time"

	"beacle/shared"
)

const (
	shellCommandOutputLimit = 32 << 10
	shellCommandIdleLimit   = 5 * time.Minute
	shellCommandMaxRuntime  = time.Hour
)

var errShellCommandIdle = errors.New("command produced no output for 5 minutes")

type shellCommandOutput struct {
	buf       bytes.Buffer
	truncated bool
	onOutput  func()
}

func (o *shellCommandOutput) Write(p []byte) (int, error) {
	n := len(p)
	if n != 0 {
		o.onOutput()
	}
	remaining := shellCommandOutputLimit - o.buf.Len()
	if n > remaining {
		o.truncated = true
		p = p[:remaining]
	}
	_, _ = o.buf.Write(p)
	return n, nil
}

func runShellCommand(command string) shared.ShellCommandStatus {
	return runShellCommandWithLimits(command, shellCommandIdleLimit, shellCommandMaxRuntime)
}

func runShellCommandWithLimits(command string, idleLimit, maxRuntime time.Duration) shared.ShellCommandStatus {
	deadline, stopDeadline := context.WithTimeout(context.Background(), maxRuntime)
	defer stopDeadline()
	ctx, cancel := context.WithCancelCause(deadline)
	defer cancel(nil)
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		home = "/"
	}
	cmd := exec.CommandContext(ctx, "/bin/sh", "-c", command)
	cmd.Dir = home
	cmd.Env = []string{"HOME=" + home, "PATH=" + shellPath, "LANG=C.UTF-8", "TERM=dumb"}
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	cmd.Cancel = func() error {
		if err := syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL); err != syscall.ESRCH {
			return err
		}
		return os.ErrProcessDone
	}
	cmd.WaitDelay = 2 * time.Second
	var mu sync.Mutex
	lastOutput := time.Now()
	var idleTimer *time.Timer
	mu.Lock()
	idleTimer = time.AfterFunc(idleLimit, func() {
		mu.Lock()
		defer mu.Unlock()
		if idleTimer == nil {
			return
		}
		if remaining := idleLimit - time.Since(lastOutput); remaining > 0 {
			idleTimer.Reset(remaining)
			return
		}
		cancel(errShellCommandIdle)
	})
	mu.Unlock()
	output := shellCommandOutput{onOutput: func() {
		mu.Lock()
		lastOutput = time.Now()
		mu.Unlock()
	}}
	cmd.Stdout, cmd.Stderr = &output, &output

	err = cmd.Run()
	mu.Lock()
	idleTimer.Stop()
	idleTimer = nil
	mu.Unlock()
	result := shared.ShellCommandStatus{Output: output.buf.String(), Truncated: output.truncated}
	var exit *exec.ExitError
	switch {
	case errors.Is(context.Cause(ctx), errShellCommandIdle):
		result.Error = errShellCommandIdle.Error()
	case errors.Is(context.Cause(ctx), context.DeadlineExceeded):
		result.Error = "command reached the 60-minute runtime limit"
	case errors.Is(err, exec.ErrWaitDelay):
		result.Error = "a background process kept the output open"
	case err == nil:
		result.ExitCode = new(int)
	case errors.As(err, &exit):
		code := exit.ExitCode()
		result.ExitCode = &code
	default:
		result.Error = err.Error()
	}
	return result
}
