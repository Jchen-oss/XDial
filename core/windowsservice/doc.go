// Package windowsservice is the Windows SCM control plane. It accepts bounded
// Profiles and the same connect, switch, disconnect and status transactions as
// the Linux service, including the shared recovery budget. It does not install
// WFP filters, routes, DNS settings or a TUN adapter.
package windowsservice
