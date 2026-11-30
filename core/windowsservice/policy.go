package windowsservice

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"strings"
)

const policyLimit = 4096

// Policy is the installer-owned admission file. It has no route, DNS, WFP or
// executable path. The service never accepts a replacement from the pipe.
type Policy struct {
	Version  int    `json:"version"`
	Pipe     string `json:"pipe"`
	UserSID  string `json:"userSID"`
	LogonSID string `json:"logonSID"`
}

func (p Policy) validate() error {
	if p.Version != 1 {
		return errors.New("unsupported service policy")
	}
	if err := validatePipeName(p.Pipe); err != nil {
		return err
	}
	if !canonicalSID(p.UserSID) || !canonicalSID(p.LogonSID) || !strings.HasPrefix(p.LogonSID, "S-1-5-5-") {
		return errors.New("explicit user and logon SID policy required")
	}
	if p.UserSID == p.LogonSID {
		return errors.New("explicit user and logon SID policy required")
	}
	return nil
}

func parsePolicy(raw []byte) (Policy, error) {
	if len(raw) == 0 || len(raw) > policyLimit {
		return Policy{}, errors.New("invalid service policy")
	}
	var policy Policy
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&policy); err != nil {
		return Policy{}, errors.New("invalid service policy")
	}
	if dec.Decode(new(any)) != io.EOF {
		return Policy{}, errors.New("invalid service policy")
	}
	if err := policy.validate(); err != nil {
		return Policy{}, err
	}
	return policy, nil
}

func validatePipeName(name string) error {
	if len(name) < 1 || len(name) > 100 {
		return errors.New("invalid pipe name")
	}
	for _, c := range name {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '.') {
			return errors.New("invalid pipe name")
		}
	}
	return nil
}

const (
	accessWriteData       = 0x00000002
	accessAppendData      = 0x00000004
	accessWriteEA         = 0x00000010
	accessWriteAttributes = 0x00000100
	accessDelete          = 0x00010000
	accessWriteDAC        = 0x00040000
	accessWriteOwner      = 0x00080000
	accessMaximumAllowed  = 0x02000000
	accessGenericAll      = 0x10000000
	accessGenericWrite    = 0x40000000
)

// mutatingPolicyAccess is the rights that can replace an admission policy.
// READ_CONTROL and SYNCHRONIZE are intentionally absent: they also appear in
// read and execute composites, so including them would reject a read-only ACE.
const mutatingPolicyAccess = accessWriteData | accessAppendData | accessWriteEA | accessWriteAttributes | accessDelete | accessWriteDAC | accessWriteOwner | accessMaximumAllowed | accessGenericAll | accessGenericWrite

func accessMutatesPolicy(mask uint32) bool {
	return mask&mutatingPolicyAccess != 0
}

// policyWriteAllowed is true only for LocalSystem, Administrators, or the
// account that is running this service. Ordinary groups such as INTERACTIVE
// cannot rewrite admission.
func policyWriteAllowed(sid, serviceSID string) bool {
	switch sid {
	case "S-1-5-18", "S-1-5-32-544":
		return true
	}
	return serviceSID != "" && sid == serviceSID
}
func canonicalSID(sid string) bool {
	if len(sid) < 8 || len(sid) > 184 || !strings.HasPrefix(sid, "S-1-") {
		return false
	}
	dashes := 0
	for i, c := range sid {
		if i == 0 {
			continue
		}
		if c == '-' {
			dashes++
			continue
		}
		if c < '0' || c > '9' {
			return false
		}
	}
	return dashes >= 3 && !strings.Contains(sid, "--") && !strings.HasSuffix(sid, "-")
}
