package libbox

import "testing"

func TestApplyAppleNEMemoryLimitDefaultsAndRespectsOverride(t *testing.T) {
	var applied int64
	if !applyAppleNEMemoryLimit("", func(limit int64) int64 {
		applied = limit
		return -1
	}) {
		t.Fatal("expected soft memory limit to be applied when GOMEMLIMIT is unset")
	}
	want := int64(50*1024*1024) * 3 / 4
	if applied != want {
		t.Fatalf("applied soft memory limit = %d, want %d", applied, want)
	}

	called := false
	if applyAppleNEMemoryLimit("40MiB", func(int64) int64 {
		called = true
		return -1
	}) {
		t.Fatal("expected explicit GOMEMLIMIT to suppress default NE memory limit")
	}
	if called {
		t.Fatal("setLimit must not be invoked when GOMEMLIMIT is set")
	}
}
