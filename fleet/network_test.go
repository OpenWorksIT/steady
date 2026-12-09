// SPDX-License-Identifier: AGPL-3.0-or-later
package main

import (
	"os"
	"strings"
	"testing"
)

func TestNetwork(t *testing.T) {
	dir := t.TempDir()
	a, b, c, tst := newFakeSteady(t), newFakeSteady(t), newFakeSteady(t), newFakeSteady(t)
	key := "fleet-key-0123456789abcdefgh"
	servers := []Server{
		{Name: "Practice A", URL: a.srv.URL, FleetKey: key},
		{Name: "Practice B", URL: b.srv.URL, FleetKey: key},
		{Name: "Practice C", URL: c.srv.URL, FleetKey: key},
		{Name: "Test server", URL: tst.srv.URL, FleetKey: key},
	}
	if err := writeJSON(dir+"/servers.json", servers); err != nil {
		t.Fatal(err)
	}
	store := NewStore(dir)
	var out strings.Builder
	last := func(f *fakeSteady) map[string]any {
		f.mu.Lock()
		defer f.mu.Unlock()
		if len(f.netSet) == 0 {
			return nil
		}
		return f.netSet[len(f.netSet)-1]
	}
	peers := func(f *fakeSteady) []string {
		var ids []string
		for _, p := range last(f)["peers"].([]any) {
			ids = append(ids, p.(map[string]any)["id"].(string))
		}
		return ids
	}

	// a live server must be on https (these fakes aren't), and every change is confirmed
	if err := networkCmd(store, []string{a.srv.URL, "on", "--yes"}, strings.NewReader(""), &out); err == nil || !strings.Contains(err.Error(), "https") {
		t.Fatalf("live on http: %v", err)
	}
	if err := networkCmd(store, []string{a.srv.URL, "on", "--test"}, strings.NewReader("no\n"), &out); err == nil || !strings.Contains(err.Error(), "not confirmed") {
		t.Fatalf("unconfirmed: %v", err)
	}
	// (these fakes are http, so they join as test servers; what matters is who peers with whom)
	for _, f := range []*fakeSteady{a, b, c} {
		if err := networkCmd(store, []string{f.srv.URL, "on", "--test", "--yes"}, strings.NewReader(""), &out); err != nil {
			t.Fatal(err)
		}
	}
	idA, idB, idC := netID(servers[0]), netID(servers[1]), netID(servers[2])
	if idA == idB || !strings.HasPrefix(idA, "127-0-0-1-") {
		t.Fatalf("ids: %q %q", idA, idB)
	}
	// each knows the other two, by the same pair key from both ends, and never its own
	if got := peers(a); len(got) != 2 || strings.Contains(strings.Join(got, " "), idA) {
		t.Fatalf("a's peers: %v", got)
	}
	self := last(b)["self"].(map[string]any)
	if self["id"] != idB || self["name"] != "Practice B" || self["test"] != true {
		t.Fatalf("b's self: %v", self)
	}
	keyOf := func(f *fakeSteady, peer string) string {
		for _, p := range last(f)["peers"].([]any) {
			if p.(map[string]any)["id"] == peer {
				return p.(map[string]any)["key"].(string)
			}
		}
		return ""
	}
	if k := keyOf(a, idB); len(k) < 32 || k != keyOf(b, idA) || k == keyOf(a, idC) {
		t.Fatalf("pair keys: %q %q %q", k, keyOf(b, idA), keyOf(a, idC))
	}
	// the keys are the fleet view's alone
	if st, err := os.Stat(dir + "/network.json"); err != nil || st.Mode().Perm() != 0o600 {
		t.Fatalf("network.json: %v %v", st, err)
	}

	// the listing names them, never a key
	out.Reset()
	if err := networkCmd(store, nil, strings.NewReader(""), &out); err != nil || !strings.Contains(out.String(), "Practice C") || strings.Contains(out.String(), keyOf(a, idB)) {
		t.Fatalf("list: %v %q", err, out.String())
	}

	// out: told so, its keys gone, the others told
	kAB := keyOf(a, idB)
	if err := networkCmd(store, []string{c.srv.URL, "off", "--yes"}, strings.NewReader(""), &out); err != nil {
		t.Fatal(err)
	}
	if last(c)["on"] != false {
		t.Fatalf("c wasn't told: %v", last(c))
	}
	if got := peers(a); len(got) != 1 || got[0] != idB || keyOf(a, idB) != kAB {
		t.Fatalf("after c left, a's peers: %v (key kept: %v)", got, keyOf(a, idB) == kAB)
	}
	n, _ := store.Network()
	for k := range n.Keys {
		if strings.Contains(k, idC) {
			t.Fatalf("c's key kept: %s", k)
		}
	}

	// a server that can't be reached is named, and the rest still told
	b.srv.Close()
	out.Reset()
	if err := networkCmd(store, []string{"push"}, strings.NewReader(""), &out); err == nil || !strings.Contains(out.String(), idB+" ") {
		t.Fatalf("push with b down: %v %q", err, out.String())
	}
	if !strings.Contains(out.String(), "told about 1") {
		t.Fatalf("a not told: %q", out.String())
	}
	_ = tst
}

func TestNetworkLiveAndTestApart(t *testing.T) {
	n := &Network{Members: map[string]*NetworkMember{
		"vr": {Name: "VR", URL: "https://vr.steadyapp.co.za"}, "jhb": {Name: "JHB", URL: "https://jhb.steadyapp.co.za"},
		"test": {Name: "Test", URL: "https://test.steadyapp.co.za", Test: true}, "test2": {Name: "Test 2", URL: "https://test2.steadyapp.co.za", Test: true},
	}, Keys: map[string]string{"test|vr": "stale"}}
	n.ensureKeys()
	if len(n.Keys) != 2 || n.Keys["jhb|vr"] == "" || n.Keys["test|test2"] == "" || n.Keys["test|vr"] != "" {
		t.Fatalf("keys: %v", n.Keys)
	}
	if p := n.peersOf("vr"); len(p) != 1 || p[0]["id"] != "jhb" {
		t.Fatalf("vr's peers: %v", p)
	}
	if p := n.peersOf("test"); len(p) != 1 || p[0]["id"] != "test2" {
		t.Fatalf("test's peers: %v", p)
	}
}
