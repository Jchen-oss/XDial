//go:build harmony

package libbox

import "fmt"

// PrepareHarmonySwitch keeps the system VPN MTU fixed across generations.
func (l *Libbox) PrepareHarmonySwitch(profile, dns, base, interfaces, name string, index int, mtu uint32, resolver AndroidServerResolver) error {
	if mtu < 1280 || mtu > 65535 {
		return fmt.Errorf("invalid system MTU")
	}
	return l.preparePacketSwitch(profile, dns, base, interfaces, name, index, resolver, mtu)
}
