package windowsservice

import "testing"

func TestUnderlayIdentityIgnoresOrderAndEmptyNetwork(t *testing.T) {
	up := uint(1) // net.FlagUp
	one := []InterfaceFact{{Name: "b", Index: 2, Flags: up, Addresses: []string{"203.0.113.10/32", "192.0.2.1/32"}}, {Name: "a", Index: 1, Flags: up, Addresses: []string{"2001:db8::1/128"}}}
	two := []InterfaceFact{{Name: "a", Index: 1, Flags: up, Addresses: []string{"2001:db8::1/128"}}, {Name: "b", Index: 2, Flags: up, Addresses: []string{"192.0.2.1/32", "203.0.113.10/32"}}}
	left, err := IdentityFromInterfaces(one)
	if err != nil || left == "" {
		t.Fatal(err, left)
	}
	right, err := IdentityFromInterfaces(two)
	if err != nil || left != right {
		t.Fatalf("order changed identity %s %s %v", left, right, err)
	}
	two[1].Addresses = []string{"203.0.113.11/32", "192.0.2.1/32"}
	changed, err := IdentityFromInterfaces(two)
	if err != nil || changed == left {
		t.Fatal("address change was ignored")
	}
	loop := []InterfaceFact{{Name: "lo", Index: 1, Flags: up, Addresses: []string{"127.0.0.1/8"}}}
	empty, err := IdentityFromInterfaces(loop)
	if err != nil || empty != "" {
		t.Fatalf("loopback identity = %q %v", empty, err)
	}
}
