//go:build linux && !android

package linuxdesktop

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/kafeifei/xdial/core/controlpipe"
)

// ServiceClient talks to an installed xdial-service. It does not start one.
type ServiceClient struct {
	Socket    string
	ServerUID uint32
}

type serviceStatus struct {
	Instance              string          `json:"instance"`
	NetworkObserverFailed bool            `json:"networkObserverFailed"`
	Revision              uint64          `json:"revision"`
	Connection            json.RawMessage `json:"connection"`
	CleanupRequired       bool            `json:"cleanupRequired"`
}

type connectionState struct {
	Desired bool   `json:"desired"`
	Epoch   int64  `json:"epoch"`
	Phase   string `json:"phase"`
	RetryAt int64  `json:"retry_at_ms"`
}

type mutation struct {
	ExpectedInstance string          `json:"expectedInstance"`
	ExpectedRevision uint64          `json:"expectedRevision"`
	Profile          json.RawMessage `json:"profile,omitempty"`
}

func (c ServiceClient) Status(ctx context.Context) (serviceStatus, error) {
	response, err := controlpipe.CallUnix(ctx, c.Socket, c.ServerUID, controlpipe.Request{Operation: "status"})
	if err != nil {
		return serviceStatus{}, err
	}
	if response.Code != "ok" {
		return serviceStatus{}, &OpError{Code: response.Code}
	}
	return decodeStatus(response.Payload)
}

func (c ServiceClient) Call(ctx context.Context, operation string, status serviceStatus, profile string) (string, serviceStatus, error) {
	body := mutation{ExpectedInstance: status.Instance, ExpectedRevision: status.Revision}
	if operation != "disconnect" {
		if len(profile) == 0 || len(profile) >= controlpipe.MaxFrame {
			return "", serviceStatus{}, &OpError{Code: "profile_exceeds_control_limit"}
		}
		body.Profile = json.RawMessage(profile)
	}
	payload, err := json.Marshal(body)
	if err != nil {
		return "", serviceStatus{}, err
	}
	request, err := json.Marshal(controlpipe.Request{Version: controlpipe.Version, ID: 1, Operation: operation, Payload: payload})
	if err != nil || len(request) == 0 || len(request) > controlpipe.MaxFrame {
		return "", serviceStatus{}, &OpError{Code: "profile_exceeds_control_limit"}
	}
	response, err := controlpipe.CallUnix(ctx, c.Socket, c.ServerUID, controlpipe.Request{Operation: operation, Payload: payload})
	if err != nil {
		return "", serviceStatus{}, err
	}
	next, decodeErr := decodeStatus(response.Payload)
	if decodeErr != nil && len(response.Payload) != 0 {
		return response.Code, serviceStatus{}, decodeErr
	}
	return response.Code, next, nil
}

func decodeStatus(raw json.RawMessage) (serviceStatus, error) {
	var status serviceStatus
	if len(raw) == 0 {
		return status, errors.New("missing service status")
	}
	if err := json.Unmarshal(raw, &status); err != nil {
		return serviceStatus{}, err
	}
	if status.Instance == "" {
		return serviceStatus{}, errors.New("missing service instance")
	}
	return status, nil
}
