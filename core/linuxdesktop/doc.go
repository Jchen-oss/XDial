//go:build linux && !android

// Package linuxdesktop is the unprivileged Linux desktop controller.
// It stores the shared profile library and speaks the existing service IPC.
// It does not install a service, change NSS, or make routing decisions.
package linuxdesktop
