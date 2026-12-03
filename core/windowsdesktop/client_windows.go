//go:build windows

package windowsdesktop

import (
	"context"
	"encoding/json"

	"github.com/kafeifei/xdial/core/controlpipe"
)

// Endpoint is the installer-published pipe. The name and server SID are not
// discovered by scanning, and no profile path is sent on this connection.
type Endpoint struct {
	Pipe      string
	ServerSID string
}

func (e Endpoint) Status(ctx context.Context) (Status, error) {
	raw, err := e.roundTrip(ctx, "status", nil)
	if err != nil {
		return Status{}, err
	}
	return decodeOutcome(raw)
}

func (e Endpoint) Call(ctx context.Context, operation string, status Status, profile string) (string, Status, error) {
	body := struct {
		ExpectedInstance string          `json:"expectedInstance"`
		ExpectedRevision uint64          `json:"expectedRevision"`
		Profile          json.RawMessage `json:"profile,omitempty"`
	}{ExpectedInstance: status.Instance, ExpectedRevision: status.Revision}
	if operation != "disconnect" {
		if profileTooLarge(profile) || RejectPath(profile) {
			return "", Status{}, &OpError{Code: "profile_exceeds_control_limit"}
		}
		body.Profile = json.RawMessage(profile)
	}
	payload, err := json.Marshal(body)
	if err != nil || len(payload) == 0 || len(payload) > controlpipe.MaxFrame {
		return "", Status{}, &OpError{Code: "profile_exceeds_control_limit"}
	}
	raw, err := e.roundTrip(ctx, operation, payload)
	if err != nil {
		return "", Status{}, err
	}
	code, next, err := decodeCode(raw)
	if err != nil {
		return "", Status{}, err
	}
	return code, next, nil
}

func (e Endpoint) roundTrip(ctx context.Context, operation string, payload []byte) ([]byte, error) {
	if e.Pipe == "" || e.ServerSID == "" {
		return nil, &OpError{Code: "service_unavailable"}
	}
	client, err := controlpipe.Dial(ctx, e.Pipe, e.ServerSID)
	if err != nil {
		return nil, &OpError{Code: "service_unavailable", Err: err}
	}
	defer client.Close()
	raw, err := client.Call(ctx, operation, payload)
	if err != nil {
		return nil, &OpError{Code: "service_unavailable", Err: err}
	}
	return raw, nil
}

func decodeOutcome(raw []byte) (Status, error) {
	_, status, err := decodeCode(raw)
	return status, err
}

func decodeCode(raw []byte) (string, Status, error) {
	var outcome struct {
		Code   string `json:"code"`
		Status Status `json:"status"`
	}
	if len(raw) == 0 || json.Unmarshal(raw, &outcome) != nil || outcome.Status.Instance == "" {
		return "", Status{}, &OpError{Code: "service_unavailable"}
	}
	if outcome.Code == "" {
		outcome.Code = "ok"
	}
	return outcome.Code, outcome.Status, nil
}
