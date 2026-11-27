//go:build linux

package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"syscall"
	"time"

	"beacle/shared"
)

const shellCommandOutputLimit = 32 << 10

type shellCommandOutput struct {
	buf       bytes.Buffer
	truncated bool
}

func (o *shellCommandOutput) Write(p []byte) (int, error) {
	n := len(p)
	remaining := shellCommandOutputLimit - o.buf.Len()
	if n > remaining {
		o.truncated = true
		p = p[:remaining]
	}
	_, _ = o.buf.Write(p)
	return n, nil
}

func runShellCommand(command string) shared.ShellCommandStatus {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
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
	var output shellCommandOutput
	cmd.Stdout, cmd.Stderr = &output, &output

	err = cmd.Run()
	result := shared.ShellCommandStatus{Output: output.buf.String(), Truncated: output.truncated}
	var exit *exec.ExitError
	switch {
	case errors.Is(ctx.Err(), context.DeadlineExceeded):
		result.Error = "command timed out after 5 minutes"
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
