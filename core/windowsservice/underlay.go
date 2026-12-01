package windowsservice

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net"
	"sort"
)

// InterfaceFact is an opaque interface snapshot. It has no route metric, DNS
// server or default-gateway field, so it cannot express a routing decision.
type InterfaceFact struct {
	Name      string   `json:"name"`
	Index     int      `json:"index"`
	MTU       int      `json:"mtu"`
	Flags     uint     `json:"flags"`
	Addresses []string `json:"addresses"`
}

// IdentityFromInterfaces returns an empty identity when no global unicast
// address is up. Callers must not treat that as permission to flatten DNS or
// choose an interface. Fact order does not affect the identity.
func IdentityFromInterfaces(facts []InterfaceFact) (string, error) {
	copied := append([]InterfaceFact(nil), facts...)
	sort.Slice(copied, func(i, j int) bool {
		if copied[i].Index == copied[j].Index {
			return copied[i].Name < copied[j].Name
		}
		return copied[i].Index < copied[j].Index
	})
	usable := false
	for i := range copied {
		sort.Strings(copied[i].Addresses)
		for _, raw := range copied[i].Addresses {
			ip, _, err := net.ParseCIDR(raw)
			if err != nil {
				ip = net.ParseIP(raw)
			}
			if ip != nil && ip.IsGlobalUnicast() && copied[i].Flags&uint(net.FlagUp) != 0 {
				usable = true
			}
		}
	}
	if !usable {
		return "", nil
	}
	data, err := json.Marshal(copied)
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:]), nil
}
