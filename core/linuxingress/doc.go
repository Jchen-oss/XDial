//go:build linux && !android

// Package linuxingress accepts native NSS lookup requests on a private Unix
// socket and attaches the kernel's caller identity. It does not resolve names,
// choose a scenario, or edit /etc/nsswitch.conf.
//
// Binding this front does not mean applications will use it. Production
// connection admission therefore keeps refusing nss-resolve and nscd until an
// isolated guest proves this front is the path those lookups actually take.
package linuxingress
