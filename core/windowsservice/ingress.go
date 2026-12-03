package windowsservice

import (
	"context"
	"encoding/json"
	"errors"
)

// ErrIngressUnavailable is the permanent boundary of this revision: no signed
// WFP or other system-ingress transaction is installed. It is not a transient
// network failure and must not start a retry loop.
var ErrIngressUnavailable = errors.New("windows system ingress is unavailable")

// IngressRequest carries an already validated Profile and an opaque underlay
// identity. The ingress must not select a scenario, rank interfaces, or accept
// a client-supplied process identity.
type IngressRequest struct {
	Profile  json.RawMessage
	Underlay string
}

// IngressLease is one committed platform transaction. Withdraw removes only
// that transaction and is idempotent.
type IngressLease interface {
	Withdraw(ctx context.Context) error
}

// IngressCandidate is an uncommitted switch. It must not withdraw the lease
// that is still carrying traffic.
type IngressCandidate interface{}

// SystemIngress executes the platform connection transaction. DNS, routing and
// forwarding remain inside sing-box once a future ingress can supply flows.
// Probe and Scope must be side-effect free.
type SystemIngress interface {
	Scope() string
	Probe(ctx context.Context) error
	Install(ctx context.Context, req IngressRequest) (IngressLease, error)
	PrepareSwitch(ctx context.Context, current IngressLease, req IngressRequest) (IngressCandidate, error)
	CommitSwitch(ctx context.Context, candidate IngressCandidate) (IngressLease, error)
	AbortSwitch(candidate IngressCandidate) error
}

// UnavailableIngress refuses every operation without touching the network.
// Production Windows uses WFPIngress with AbsentCallout. This type remains for
// tests that need a scope of none.
type UnavailableIngress struct{}

func (UnavailableIngress) Scope() string { return "none" }
func (UnavailableIngress) Probe(context.Context) error {
	return ErrIngressUnavailable
}
func (UnavailableIngress) Install(context.Context, IngressRequest) (IngressLease, error) {
	return nil, ErrIngressUnavailable
}
func (UnavailableIngress) PrepareSwitch(context.Context, IngressLease, IngressRequest) (IngressCandidate, error) {
	return nil, ErrIngressUnavailable
}
func (UnavailableIngress) CommitSwitch(context.Context, IngressCandidate) (IngressLease, error) {
	return nil, ErrIngressUnavailable
}
func (UnavailableIngress) AbortSwitch(IngressCandidate) error { return nil }
