package windowsservice

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"time"
)

const (
	ingressScopeWFP       = "wfp"
	ingressScopeWFPAbsent = "wfp-absent"
	flowDrainBound        = time.Second
)

// ErrStaleDNSSnapshot means the captured system DNS facts are not bound to the
// underlay being committed. The old snapshot must be left, not reused as a resolver.
var ErrStaleDNSSnapshot = errors.New("windows DNS snapshot does not match the underlay")

// GenerationSpec is an opaque platform reservation. It has no process identity
// and no route or resolver choice. ProfileDigest is not a policy.
type GenerationSpec struct {
	Underlay      string
	ProfileDigest string
}

// Generation is one callout admission epoch. Its ID comes from the port.
type Generation struct {
	ID string
}

// DNSSnapshot is an opaque capture of system DNS facts. ID is not a resolver address.
type DNSSnapshot struct {
	ID       string
	Underlay string
}

// CalloutPort is the signed WFP callout boundary. Present and every mutation
// must be refused until that driver is installed by a separate transaction.
// This package does not add filters, routes, DNS settings, or a driver.
//
// CloseGeneration returning an error means the generation is still open.
// RestoreDNS, RejectNew, Admit, and CloseGeneration are idempotent.
type CalloutPort interface {
	Present(ctx context.Context) error
	BeginGeneration(ctx context.Context, spec GenerationSpec) (Generation, error)
	ProtectLoop(ctx context.Context, gen Generation) error
	Admit(ctx context.Context, gen Generation) error
	RejectNew(ctx context.Context, gen Generation) error
	Drain(ctx context.Context, gen Generation, bound time.Duration) error
	CloseGeneration(ctx context.Context, gen Generation) error
	ReadDNS(ctx context.Context, underlay string) (DNSSnapshot, error)
	TakeoverDNS(ctx context.Context, snap DNSSnapshot, gen Generation) error
	RestoreDNS(ctx context.Context, snap DNSSnapshot) error
}

// AbsentCallout is the production port. No signed callout ships in this repo,
// so it never mutates the system.
type AbsentCallout struct{}

func (AbsentCallout) Present(context.Context) error { return ErrIngressUnavailable }
func (AbsentCallout) BeginGeneration(context.Context, GenerationSpec) (Generation, error) {
	return Generation{}, ErrIngressUnavailable
}
func (AbsentCallout) ProtectLoop(context.Context, Generation) error { return ErrIngressUnavailable }
func (AbsentCallout) Admit(context.Context, Generation) error       { return ErrIngressUnavailable }
func (AbsentCallout) RejectNew(context.Context, Generation) error   { return ErrIngressUnavailable }
func (AbsentCallout) Drain(context.Context, Generation, time.Duration) error {
	return ErrIngressUnavailable
}
func (AbsentCallout) CloseGeneration(context.Context, Generation) error { return ErrIngressUnavailable }
func (AbsentCallout) ReadDNS(context.Context, string) (DNSSnapshot, error) {
	return DNSSnapshot{}, ErrIngressUnavailable
}
func (AbsentCallout) TakeoverDNS(context.Context, DNSSnapshot, Generation) error {
	return ErrIngressUnavailable
}
func (AbsentCallout) RestoreDNS(context.Context, DNSSnapshot) error { return ErrIngressUnavailable }

// WFPIngress is the Windows system-ingress adapter. sing-box still owns
// per-flow DNS, routing, and forwarding once a future callout can deliver flows.
type WFPIngress struct {
	port CalloutPort
}

func NewWFPIngress(port CalloutPort) *WFPIngress {
	if port == nil {
		port = AbsentCallout{}
	}
	return &WFPIngress{port: port}
}

func (w *WFPIngress) Scope() string {
	if w == nil || w.port == nil || w.port.Present(context.Background()) != nil {
		return ingressScopeWFPAbsent
	}
	return ingressScopeWFP
}

func (w *WFPIngress) Probe(ctx context.Context) error {
	if w == nil || w.port == nil {
		return ErrIngressUnavailable
	}
	err := w.port.Present(ctx)
	if err == nil {
		return nil
	}
	if errors.Is(err, ErrIngressUnavailable) {
		return err
	}
	return errors.Join(ErrIngressUnavailable, err)
}

func (w *WFPIngress) Install(ctx context.Context, req IngressRequest) (IngressLease, error) {
	if err := w.Probe(ctx); err != nil {
		return nil, err
	}
	gen, snap, err := w.prepare(ctx, nil, req)
	if err != nil {
		return nil, err
	}
	lease := &wfpLease{ingress: w, gen: gen, dns: snap}
	if err = w.handoff(ctx, nil, lease); err != nil {
		if !lease.closed {
			_ = w.port.CloseGeneration(ctx, gen)
		}
		return nil, err
	}
	return lease, nil
}

func (w *WFPIngress) PrepareSwitch(ctx context.Context, current IngressLease, req IngressRequest) (IngressCandidate, error) {
	if err := w.Probe(ctx); err != nil {
		return nil, err
	}
	old, err := leasedGeneration(current)
	if err != nil {
		return nil, err
	}
	gen, snap, err := w.prepare(ctx, old, req)
	if err != nil {
		return nil, err
	}
	return &wfpCandidate{ingress: w, current: old, gen: gen, dns: snap}, nil
}

func (w *WFPIngress) CommitSwitch(ctx context.Context, candidate IngressCandidate) (IngressLease, error) {
	cand, ok := candidate.(*wfpCandidate)
	if !ok || cand == nil || cand.closed || cand.ingress != w {
		return nil, errors.New("windows ingress candidate is not prepared")
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	next := &wfpLease{ingress: w, gen: cand.gen, dns: cand.dns}
	if err := w.handoff(ctx, cand.current, next); err != nil {
		if next.closed {
			cand.closed = true
		}
		return nil, err
	}
	cand.closed = true
	return next, nil
}

func (w *WFPIngress) AbortSwitch(candidate IngressCandidate) {
	cand, ok := candidate.(*wfpCandidate)
	if !ok || cand == nil || cand.closed || cand.ingress != w {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = w.port.CloseGeneration(ctx, cand.gen)
	cand.closed = true
}

func (w *WFPIngress) prepare(ctx context.Context, current *wfpLease, req IngressRequest) (Generation, DNSSnapshot, error) {
	if req.Underlay == "" {
		return Generation{}, DNSSnapshot{}, errors.New("windows ingress requires an underlay identity")
	}
	gen, err := w.port.BeginGeneration(ctx, GenerationSpec{Underlay: req.Underlay, ProfileDigest: profileDigest(req.Profile)})
	if err != nil {
		return Generation{}, DNSSnapshot{}, err
	}
	snap, err := w.port.ReadDNS(ctx, req.Underlay)
	if err != nil {
		_ = w.port.CloseGeneration(ctx, gen)
		return Generation{}, DNSSnapshot{}, err
	}
	if snap.ID == "" || snap.Underlay != req.Underlay {
		_ = w.port.CloseGeneration(ctx, gen)
		if current != nil && current.dns.Underlay != req.Underlay && !current.closed {
			_ = w.port.RestoreDNS(ctx, current.dns)
		}
		return Generation{}, DNSSnapshot{}, ErrStaleDNSSnapshot
	}
	return gen, snap, nil
}

func (w *WFPIngress) handoff(ctx context.Context, old *wfpLease, next *wfpLease) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := w.port.ProtectLoop(ctx, next.gen); err != nil {
		return err
	}
	if old != nil && !old.closed && old.dns.Underlay != next.dns.Underlay {
		if err := w.port.RestoreDNS(ctx, old.dns); err != nil {
			return err
		}
	}
	if err := w.port.Admit(ctx, next.gen); err != nil {
		return err
	}
	if old != nil && !old.closed {
		if err := w.port.RejectNew(ctx, old.gen); err != nil {
			return errors.Join(err, w.rollbackAdmit(ctx, old, next))
		}
	}
	if err := w.port.TakeoverDNS(ctx, next.dns, next.gen); err != nil {
		return errors.Join(err, w.rollbackAdmit(ctx, old, next))
	}
	if old == nil || old.closed {
		return nil
	}
	if err := w.retire(ctx, old); err != nil {
		return errors.Join(err, w.rollbackAdmit(ctx, old, next))
	}
	return nil
}

func (w *WFPIngress) retire(ctx context.Context, old *wfpLease) error {
	if err := w.port.Drain(ctx, old.gen, flowDrainBound); err != nil {
		return err
	}
	if err := w.port.CloseGeneration(ctx, old.gen); err != nil {
		return err
	}
	old.closed = true
	return nil
}

func (w *WFPIngress) rollbackAdmit(ctx context.Context, old *wfpLease, next *wfpLease) error {
	var err error
	if old != nil && !old.closed {
		err = w.port.RestoreDNS(ctx, old.dns)
		if admitErr := w.port.Admit(ctx, old.gen); admitErr != nil {
			err = errors.Join(err, admitErr)
		}
	} else if next.dns.ID != "" {
		err = w.port.RestoreDNS(ctx, next.dns)
	}
	if rejectErr := w.port.RejectNew(ctx, next.gen); rejectErr != nil {
		err = errors.Join(err, rejectErr)
	}
	if drainErr := w.port.Drain(ctx, next.gen, flowDrainBound); drainErr != nil {
		err = errors.Join(err, drainErr)
	}
	if closeErr := w.port.CloseGeneration(ctx, next.gen); closeErr != nil {
		err = errors.Join(err, closeErr)
	} else {
		next.closed = true
	}
	return err
}

type wfpLease struct {
	ingress *WFPIngress
	gen     Generation
	dns     DNSSnapshot
	closed  bool
}

func (l *wfpLease) Withdraw(ctx context.Context) error {
	if l == nil || l.closed {
		return nil
	}
	port := l.ingress.port
	if err := port.RejectNew(ctx, l.gen); err != nil {
		return err
	}
	if err := port.Drain(ctx, l.gen, flowDrainBound); err != nil {
		return err
	}
	if err := port.RestoreDNS(ctx, l.dns); err != nil {
		return err
	}
	if err := port.CloseGeneration(ctx, l.gen); err != nil {
		return err
	}
	l.closed = true
	return nil
}

type wfpCandidate struct {
	ingress *WFPIngress
	current *wfpLease
	gen     Generation
	dns     DNSSnapshot
	closed  bool
}

func leasedGeneration(current IngressLease) (*wfpLease, error) {
	if current == nil {
		return nil, nil
	}
	old, ok := current.(*wfpLease)
	if !ok {
		return nil, errors.New("windows ingress lease is not a WFP generation")
	}
	if old.closed {
		return nil, errors.New("committed windows ingress is already withdrawn")
	}
	return old, nil
}

func profileDigest(profile []byte) string {
	sum := sha256.Sum256(profile)
	return hex.EncodeToString(sum[:])
}
