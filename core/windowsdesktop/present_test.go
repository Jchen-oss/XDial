package windowsdesktop

import (
	"errors"
	"strings"
	"testing"
)

func TestPresentKeepsIngressFailureVisible(t *testing.T) {
	view := View{Phase: "disconnected", Code: "ingress_unavailable", IngressScope: "wfp-absent"}
	idleStatus, idleDetail := Present(view, Outcome{})
	status, detail := Present(view, Outcome{Action: "connect", Code: "ingress_unavailable"})
	if status == idleStatus || detail == idleDetail {
		t.Fatalf("failed connect looks idle: %q / %q", status, detail)
	}
	if !strings.HasPrefix(status, "连接失败") || strings.Contains(status, "已连接") {
		t.Fatalf("status %q", status)
	}
	if !strings.Contains(detail, "ingress_unavailable") || !strings.Contains(detail, "流量没有被接管") {
		t.Fatalf("detail %q", detail)
	}
}

func TestPresentClearsAfterSuccessfulAction(t *testing.T) {
	view := View{Phase: "disconnected", IngressScope: "wfp-absent"}
	status, detail := Present(view, Outcome{Action: "disconnect"})
	if status != "未连接" || strings.Contains(detail, "失败") {
		t.Fatalf("stale failure after success: %q / %q", status, detail)
	}
}

func TestPresentPending(t *testing.T) {
	status, _ := Present(View{Phase: "disconnected"}, Outcome{Action: "connect", Pending: true})
	if status != "正在连接…" {
		t.Fatalf("status %q", status)
	}
}

func TestOutcomeCode(t *testing.T) {
	if code := OutcomeCode(View{}, nil); code != "" {
		t.Fatalf("success code %q", code)
	}
	wrapped := errors.Join(errors.New("context"), &OpError{Code: "maintenance_required"})
	if code := OutcomeCode(View{}, wrapped); code != "maintenance_required" {
		t.Fatalf("op code %q", code)
	}
	if code := OutcomeCode(View{Code: "no_scenario"}, ErrNoScenario); code != "no_scenario" {
		t.Fatalf("view code %q", code)
	}
	if code := OutcomeCode(View{}, errors.New("pipe closed")); code != "service_unavailable" {
		t.Fatalf("fallback code %q", code)
	}
}
