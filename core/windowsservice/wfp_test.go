package windowsservice

import (
	"context"
	"errors"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestAbsentCalloutRefusesWithoutMutation(t *testing.T) {
	port := &recordingPort{present: ErrIngressUnavailable}
	ingress := NewWFPIngress(port)
	if ingress.Scope() != ingressScopeWFPAbsent {
		t.Fatalf("scope = %s", ingress.Scope())
	}
	ctx := context.Background()
	if err := ingress.Probe(ctx); !errors.Is(err, ErrIngressUnavailable) {
		t.Fatalf("probe = %v", err)
	}
	if _, err := ingress.Install(ctx, IngressRequest{Underlay: "net-a", Profile: []byte("profile")}); !errors.Is(err, ErrIngressUnavailable) {
		t.Fatalf("install = %v", err)
	}
	if _, err := ingress.PrepareSwitch(ctx, nil, IngressRequest{Underlay: "net-a"}); !errors.Is(err, ErrIngressUnavailable) {
		t.Fatalf("prepare = %v", err)
	}
	for _, step := range port.steps {
		if step != "Present" {
			t.Fatalf("absent port mutated the system: %v", port.steps)
		}
	}
	spec := GenerationSpec{}
	snap := DNSSnapshot{}
	if _, ok := reflect.TypeOf(spec).FieldByName("ProcessID"); ok {
		t.Fatal("generation spec accepts a process identity")
	}
	if _, ok := reflect.TypeOf(snap).FieldByName("Resolver"); ok {
		t.Fatal("DNS snapshot stores a resolver choice")
	}
}

func TestInstallOrderAndDNSRollback(t *testing.T) {
	port := &recordingPort{}
	ingress := NewWFPIngress(port)
	ctx := context.Background()
	lease, err := ingress.Install(ctx, IngressRequest{Underlay: "net-a", Profile: []byte("profile")})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{"Present", "BeginGeneration", "ReadDNS", "ProtectLoop", "Admit", "TakeoverDNS"}
	if strings.Join(port.steps, ",") != strings.Join(want, ",") {
		t.Fatalf("install steps = %v", port.steps)
	}
	port.steps = nil
	if err = lease.Withdraw(ctx); err != nil {
		t.Fatal(err)
	}
	want = []string{"RejectNew", "Drain", "RestoreDNS", "CloseGeneration"}
	if strings.Join(port.steps, ",") != strings.Join(want, ",") {
		t.Fatalf("withdraw steps = %v", port.steps)
	}
	if port.bounds[0] != flowDrainBound {
		t.Fatalf("drain bound = %s", port.bounds[0])
	}
	port.steps = nil
	if err = lease.Withdraw(ctx); err != nil || len(port.steps) != 0 {
		t.Fatalf("second withdraw err=%v steps=%v", err, port.steps)
	}

	port = &recordingPort{takeoverErr: errors.New("dns refused")}
	ingress = NewWFPIngress(port)
	if _, err = ingress.Install(ctx, IngressRequest{Underlay: "net-a", Profile: []byte("profile")}); err == nil {
		t.Fatal("dns failure committed")
	}
	if !containsAll(port.steps, []string{"Admit", "TakeoverDNS", "RestoreDNS", "RejectNew", "Drain", "CloseGeneration"}) {
		t.Fatalf("dns rollback steps = %v", port.steps)
	}
	if indexOf(port.steps, "TakeoverDNS") > indexOf(port.steps, "RestoreDNS") {
		t.Fatal("restore did not follow the failed takeover")
	}
}

func TestPrepareKeepsCommittedLease(t *testing.T) {
	port := &recordingPort{}
	ingress := NewWFPIngress(port)
	ctx := context.Background()
	lease, err := ingress.Install(ctx, IngressRequest{Underlay: "net-a", Profile: []byte("old")})
	if err != nil {
		t.Fatal(err)
	}
	port.steps = nil
	candidate, err := ingress.PrepareSwitch(ctx, lease, IngressRequest{Underlay: "net-a", Profile: []byte("new")})
	if err != nil {
		t.Fatal(err)
	}
	for _, step := range port.steps {
		if step == "RejectNew" || step == "RestoreDNS" || step == "CloseGeneration" || step == "Admit" || step == "TakeoverDNS" {
			t.Fatalf("prepare touched the committed lease: %v", port.steps)
		}
	}
	ingress.AbortSwitch(candidate)
	if !hasStep(port.detail, "CloseGeneration:g2") {
		t.Fatalf("abort did not close only the candidate: %v", port.steps)
	}
	if hasStep(port.detail, "CloseGeneration:g1") || hasStep(port.detail, "RejectNew:g1") {
		t.Fatalf("abort touched the committed generation: %v", port.steps)
	}
	port.steps = nil
	if err = lease.Withdraw(ctx); err != nil {
		t.Fatal(err)
	}
	if !hasStep(port.detail, "RejectNew:g1") {
		t.Fatalf("committed lease was already withdrawn: %v", port.detail)
	}
}

func TestCommitSwitchRollsBackDNSAndUnderlayChangeExitsSnapshot(t *testing.T) {
	port := &recordingPort{}
	ingress := NewWFPIngress(port)
	ctx := context.Background()
	lease, err := ingress.Install(ctx, IngressRequest{Underlay: "net-a", Profile: []byte("old")})
	if err != nil {
		t.Fatal(err)
	}
	port.failTakeovers = 1
	port.steps = nil
	port.detail = nil
	candidate, err := ingress.PrepareSwitch(ctx, lease, IngressRequest{Underlay: "net-a", Profile: []byte("new")})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = ingress.CommitSwitch(ctx, candidate); err == nil {
		t.Fatal("dns failure committed the switch")
	}
	if !hasStep(port.detail, "Admit:g1") || !hasStep(port.detail, "RestoreDNS:snap-1") || !hasStep(port.detail, "TakeoverDNS:snap-1") || !hasStep(port.detail, "CloseGeneration:g2") {
		t.Fatalf("failed switch did not restore the old takeover: %v", port.detail)
	}
	if hasStep(port.detail, "CloseGeneration:g1") {
		t.Fatal("failed switch closed the committed generation")
	}
	if port.active != "g1" {
		t.Fatalf("active DNS = %q", port.active)
	}
	port.steps = nil
	if err = lease.Withdraw(ctx); err != nil || !hasStep(port.detail, "RejectNew:g1") {
		t.Fatalf("old lease after failed switch err=%v steps=%v", err, port.steps)
	}

	port = &recordingPort{readUnderlay: "net-a"}
	ingress = NewWFPIngress(port)
	lease, err = ingress.Install(ctx, IngressRequest{Underlay: "net-a", Profile: []byte("old")})
	if err != nil {
		t.Fatal(err)
	}
	port.readUnderlay = "net-stale"
	port.steps = nil
	if _, err = ingress.PrepareSwitch(ctx, lease, IngressRequest{Underlay: "net-b", Profile: []byte("new")}); !errors.Is(err, ErrStaleDNSSnapshot) {
		t.Fatalf("stale snapshot err = %v", err)
	}
	if !hasStep(port.detail, "RestoreDNS:snap-1") {
		t.Fatalf("fact change reused the old snapshot: %v", port.detail)
	}
	if hasStep(port.steps, "TakeoverDNS") {
		t.Fatal("stale snapshot was taken over")
	}
}

func TestUnderlayChangeCommitsNewSnapshotAfterExitingOld(t *testing.T) {
	port := &recordingPort{readUnderlay: "net-a"}
	ingress := NewWFPIngress(port)
	ctx := context.Background()
	lease, err := ingress.Install(ctx, IngressRequest{Underlay: "net-a", Profile: []byte("old")})
	if err != nil {
		t.Fatal(err)
	}
	port.readUnderlay = "net-b"
	candidate, err := ingress.PrepareSwitch(ctx, lease, IngressRequest{Underlay: "net-b", Profile: []byte("new")})
	if err != nil {
		t.Fatal(err)
	}
	port.detail = nil
	if _, err = ingress.CommitSwitch(ctx, candidate); err != nil {
		t.Fatal(err)
	}
	want := []string{"ProtectLoop:g2", "RestoreDNS:snap-1", "Admit:g2", "RejectNew:g1", "TakeoverDNS:snap-2", "Drain:g1", "CloseGeneration:g1"}
	if strings.Join(port.detail, ",") != strings.Join(want, ",") {
		t.Fatalf("underlay switch = %v", port.detail)
	}
}

func TestFailedCleanupKeepsALeaseAndIgnoresCanceledContext(t *testing.T) {
	port := &recordingPort{}
	ingress := NewWFPIngress(port)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	lease, err := ingress.Install(ctx, IngressRequest{Underlay: "net-a", Profile: []byte("profile")})
	if lease != nil || !errors.Is(err, context.Canceled) || hasStep(port.steps, "CloseCanceled") {
		t.Fatalf("canceled cleanup lease=%v err=%v steps=%v", lease, err, port.steps)
	}
	if !hasStep(port.detail, "CloseGeneration:g1") {
		t.Fatalf("canceled install left a generation: %v", port.detail)
	}

	port = &recordingPort{protectErr: errors.New("loop"), closeErr: errors.New("still open")}
	ingress = NewWFPIngress(port)
	lease, err = ingress.Install(context.Background(), IngressRequest{Underlay: "net-a", Profile: []byte("profile")})
	if err == nil || lease == nil {
		t.Fatalf("close failure dropped the generation lease=%v err=%v", lease, err)
	}
	port.closeErr = nil
	if err = lease.Withdraw(context.Background()); err != nil {
		t.Fatal(err)
	}

	port = &recordingPort{}
	ingress = NewWFPIngress(port)
	lease, err = ingress.Install(context.Background(), IngressRequest{Underlay: "net-a", Profile: []byte("old")})
	if err != nil {
		t.Fatal(err)
	}
	candidate, err := ingress.PrepareSwitch(context.Background(), lease, IngressRequest{Underlay: "net-a", Profile: []byte("new")})
	if err != nil {
		t.Fatal(err)
	}
	port.closeErr = errors.New("still open")
	if err = ingress.AbortSwitch(candidate); err == nil {
		t.Fatal("abort hid a close failure")
	}
	if err = ingress.AbortSwitch(candidate); err == nil {
		t.Fatal("retained candidate was marked closed")
	}
	port.closeErr = nil
	if err = ingress.ReleasePending(context.Background()); err != nil {
		t.Fatal(err)
	}
}

func TestLoopProtectionPrecedesAdmission(t *testing.T) {
	port := &recordingPort{protectErr: errors.New("loop open")}
	ingress := NewWFPIngress(port)
	if _, err := ingress.Install(context.Background(), IngressRequest{Underlay: "net-a", Profile: []byte("profile")}); err == nil {
		t.Fatal("unprotected ingress committed")
	}
	if hasStep(port.steps, "Admit") || hasStep(port.steps, "TakeoverDNS") {
		t.Fatalf("admission ran without loop protection: %v", port.steps)
	}
	if !hasStep(port.detail, "CloseGeneration:g1") {
		t.Fatalf("failed protection left a generation: %v", port.detail)
	}
}

func TestSuccessfulSwitchRetiresOldGenerationAfterDNS(t *testing.T) {
	port := &recordingPort{}
	ingress := NewWFPIngress(port)
	ctx := context.Background()
	lease, err := ingress.Install(ctx, IngressRequest{Underlay: "net-a", Profile: []byte("old")})
	if err != nil {
		t.Fatal(err)
	}
	port.steps = nil
	candidate, err := ingress.PrepareSwitch(ctx, lease, IngressRequest{Underlay: "net-a", Profile: []byte("new")})
	if err != nil {
		t.Fatal(err)
	}
	port.detail = nil
	next, err := ingress.CommitSwitch(ctx, candidate)
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"ProtectLoop:g2", "Admit:g2", "RejectNew:g1", "TakeoverDNS:snap-2", "Drain:g1", "CloseGeneration:g1",
	}
	if strings.Join(port.detail, ",") != strings.Join(want, ",") {
		t.Fatalf("switch detail = %v", port.detail)
	}
	if err = lease.Withdraw(ctx); err != nil {
		t.Fatal(err)
	}
	port.steps = nil
	port.detail = nil
	if err = next.Withdraw(ctx); err != nil {
		t.Fatal(err)
	}
	if strings.Join(port.detail, ",") != "RejectNew:g2,Drain:g2,RestoreDNS:snap-2,CloseGeneration:g2" {
		t.Fatalf("new withdraw = %v", port.detail)
	}
}

type recordingPort struct {
	present       error
	readUnderlay  string
	protectErr    error
	closeErr      error
	takeoverErr   error
	failTakeovers int
	active        string
	steps         []string
	detail        []string
	bounds        []time.Duration
	n             int
	snapN         int
}

func (p *recordingPort) Present(context.Context) error {
	p.steps = append(p.steps, "Present")
	return p.present
}

func (p *recordingPort) BeginGeneration(context.Context, GenerationSpec) (Generation, error) {
	p.n++
	id := "g" + itoa(p.n)
	p.steps = append(p.steps, "BeginGeneration")
	return Generation{ID: id}, nil
}

func (p *recordingPort) ProtectLoop(_ context.Context, gen Generation) error {
	p.note("ProtectLoop", gen.ID)
	return p.protectErr
}

func (p *recordingPort) Admit(_ context.Context, gen Generation) error {
	p.note("Admit", gen.ID)
	return nil
}

func (p *recordingPort) RejectNew(_ context.Context, gen Generation) error {
	p.note("RejectNew", gen.ID)
	return nil
}

func (p *recordingPort) Drain(_ context.Context, gen Generation, bound time.Duration) error {
	p.bounds = append(p.bounds, bound)
	p.note("Drain", gen.ID)
	return nil
}

func (p *recordingPort) CloseGeneration(ctx context.Context, gen Generation) error {
	p.note("CloseGeneration", gen.ID)
	if ctx.Err() != nil {
		p.steps = append(p.steps, "CloseCanceled")
	}
	return p.closeErr
}

func (p *recordingPort) ReadDNS(_ context.Context, underlay string) (DNSSnapshot, error) {
	p.snapN++
	got := p.readUnderlay
	if got == "" {
		got = underlay
	}
	p.steps = append(p.steps, "ReadDNS")
	return DNSSnapshot{ID: "snap-" + itoa(p.snapN), Underlay: got}, nil
}

func (p *recordingPort) TakeoverDNS(_ context.Context, snap DNSSnapshot, gen Generation) error {
	p.note("TakeoverDNS", snap.ID)
	if snap.Underlay == "" || gen.ID == "" {
		return errors.New("takeover missing facts")
	}
	if p.failTakeovers > 0 {
		p.failTakeovers--
		return errors.New("dns refused")
	}
	if p.takeoverErr != nil {
		return p.takeoverErr
	}
	p.active = gen.ID
	return nil
}

func (p *recordingPort) RestoreDNS(_ context.Context, snap DNSSnapshot) error {
	p.note("RestoreDNS", snap.ID)
	p.active = ""
	return nil
}

func (p *recordingPort) note(step, id string) {
	p.steps = append(p.steps, step)
	if id != "" {
		p.detail = append(p.detail, step+":"+id)
	}
}

func hasStep(steps []string, want string) bool {
	for _, step := range steps {
		if step == want {
			return true
		}
	}
	return false
}

func containsAll(steps, want []string) bool {
	for _, item := range want {
		if !hasStep(steps, item) {
			return false
		}
	}
	return true
}

func indexOf(steps []string, want string) int {
	for i, step := range steps {
		if step == want {
			return i
		}
	}
	return -1
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var buf [8]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	return string(buf[i:])
}
