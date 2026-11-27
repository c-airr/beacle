//go:build !linux

package main

import "beacle/shared"

func runShellCommand(string) shared.ShellCommandStatus {
	return shared.ShellCommandStatus{Error: "shell commands require a Linux agent"}
}
