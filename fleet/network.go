// Steady's network of practices' servers (docs/SHARING.md): which servers may talk to each
// other directly, to share a patient between practices when that patient says yes on their phone.
// The fleet view only introduces them: it makes a key for each pair of servers and tells each
// server its own id and, for every other server of the same kind (live with live, test with test),
// its address and the key the two share. Patient data never passes through here.
//
//	fleet network                          the servers in the network
//	fleet network <server> on [--test] [--yes]
//	                                       add a server (--test: a test server, which talks only to
//	                                       other test servers) and tell every server of its kind
//	fleet network <server> off [--yes]     take it out: its keys are thrown away and the others told
//	fleet network push                     tell every server its peers again (after an address changes)
//
// network.json holds the members and the pair keys, readable only by the fleet view.
// SPDX-License-Identifier: AGPL-3.0-or-later
package main

import (
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"sort"
	"strings"
	"syscall"
	"time"
)

// NetworkMember is one server in the network.
type NetworkMember struct {
	Name  string    `json:"name"`
	URL   string    `json:"url"`
	Test  bool      `json:"test"`
	Added time.Time `json:"added"`
}

// Network is network.json: the members by id, and a key for each pair ("a|b", ids in order).
type Network struct {
	Members map[string]*NetworkMember `json:"members"`
	Keys    map[string]string         `json:"keys"`
}

// netID: the id a server goes by in the network, its short name in letters, digits and dashes.
func netID(sv Server) string {
	short := sv.ShortName()
	if net.ParseIP(short) != nil {
		// an address without a name (tests): the port tells servers on one machine apart
		short = strings.SplitN(strings.TrimPrefix(strings.TrimPrefix(sv.URL, "https://"), "http://"), "/", 2)[0]
	}
	id := strings.Map(func(r rune) rune {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-' {
			return r
		}
		return '-'
	}, strings.ToLower(short))
	id = strings.Trim(id, "-")
	if len(id) > 40 {
		id = id[:40]
	}
	return id
}

func pairKey(a, b string) string {
	if a > b {
		a, b = b, a
	}
	return a + "|" + b
}

// withNetwork reads network.json, lets fn change it, and writes it back, under a lock.
func (s *Store) withNetwork(fn func(*Network) (bool, error)) error {
	lock, err := os.OpenFile(s.path("network.lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	n, err := s.Network()
	if err != nil {
		return err
	}
	changed, err := fn(n)
	if err != nil || !changed {
		return err
	}
	return writeJSON(s.path("network.json"), n)
}

// Network: the network as it stands (empty when there's no file yet).
func (s *Store) Network() (*Network, error) {
	var n Network
	if err := readJSON(s.path("network.json"), &n); err != nil {
		return nil, fmt.Errorf("network.json: %w", err)
	}
	if n.Members == nil {
		n.Members = map[string]*NetworkMember{}
	}
	if n.Keys == nil {
		n.Keys = map[string]string{}
	}
	return &n, nil
}

// peersOf: the members of the same kind as id, in order, with the key each shares with id.
func (n *Network) peersOf(id string) []map[string]any {
	me := n.Members[id]
	var ids []string
	for other, m := range n.Members {
		if other != id && me != nil && m.Test == me.Test {
			ids = append(ids, other)
		}
	}
	sort.Strings(ids)
	out := []map[string]any{}
	for _, other := range ids {
		m := n.Members[other]
		if k := n.Keys[pairKey(id, other)]; k != "" {
			out = append(out, map[string]any{"id": other, "name": m.Name, "url": strings.TrimRight(m.URL, "/"), "key": k})
		}
	}
	return out
}

// ensureKeys makes a key for every pair of members of the same kind that hasn't one, and drops
// keys for pairs that no longer both belong.
func (n *Network) ensureKeys() {
	for k := range n.Keys {
		parts := strings.SplitN(k, "|", 2)
		a, b := n.Members[parts[0]], n.Members[parts[len(parts)-1]]
		if len(parts) != 2 || a == nil || b == nil || a.Test != b.Test {
			delete(n.Keys, k)
		}
	}
	for a, ma := range n.Members {
		for b, mb := range n.Members {
			if a < b && ma.Test == mb.Test && n.Keys[pairKey(a, b)] == "" {
				n.Keys[pairKey(a, b)] = newCommunityKey()
			}
		}
	}
}

func networkCmd(store *Store, args []string, in io.Reader, out io.Writer) error {
	pos := positional(args)
	if len(pos) == 0 {
		return listNetwork(store, out)
	}
	if pos[0] == "push" && len(pos) == 1 {
		return pushNetwork(store, out, "")
	}
	if len(pos) != 2 || (pos[1] != "on" && pos[1] != "off") {
		return fmt.Errorf("usage: fleet network [<server> on [--test] | <server> off | push] [--yes]")
	}
	sv, err := findServer(store, pos[0])
	if err != nil {
		return err
	}
	id := netID(sv)
	if id == "" {
		return fmt.Errorf("%s has no short name to go by in the network", sv.URL)
	}
	if pos[1] == "on" {
		test := hasFlag(args, "--test")
		kind := "live practices' servers"
		if test {
			kind = "test servers"
		}
		if !test && !strings.HasPrefix(sv.URL, "https://") {
			return fmt.Errorf("%s isn't on https://: a live server must be, for the others to reach it", sv.Name)
		}
		if err := confirm(in, out, sv, "add it to Steady's network of "+kind+" (patients can then be shared with those practices when they say yes)", args); err != nil {
			return err
		}
		err = store.withNetwork(func(n *Network) (bool, error) {
			m := n.Members[id]
			if m == nil {
				m = &NetworkMember{Added: time.Now().UTC()}
				n.Members[id] = m
			}
			m.Name, m.URL, m.Test = sv.Name, strings.TrimRight(sv.URL, "/"), test
			n.ensureKeys()
			return true, nil
		})
		if err != nil {
			return err
		}
		store.Audit(actor(), "ssh", "network on", sv.Name+map[bool]string{true: " (test)", false: ""}[test])
		fmt.Fprintf(out, "%s is in the network as %q.\n", sv.Name, id)
		return pushNetwork(store, out, "")
	}
	// off
	n, err := store.Network()
	if err != nil {
		return err
	}
	if n.Members[id] == nil {
		return fmt.Errorf("%s isn't in the network", sv.Name)
	}
	if err := confirm(in, out, sv, "take it out of Steady's network (patients shared with other practices stop being shared, both ways)", args); err != nil {
		return err
	}
	err = store.withNetwork(func(n *Network) (bool, error) {
		delete(n.Members, id)
		n.ensureKeys()
		return true, nil
	})
	if err != nil {
		return err
	}
	store.Audit(actor(), "ssh", "network off", sv.Name)
	p := NewPoller(store)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if _, err := p.post(ctx, sv, "/api/steady/fleet/network", map[string]any{"on": false}); err != nil {
		fmt.Fprintf(out, "  %-12s couldn't be told it's out (%v): its keys are gone, so the others won't answer it\n", id, err)
	} else {
		fmt.Fprintf(out, "  %-12s out of the network\n", id)
	}
	return pushNetwork(store, out, "")
}

// pushNetwork tells every member (or only `only`) its id and its peers. A server that can't be
// reached is named and skipped; run `fleet network push` again once it's back.
func pushNetwork(store *Store, out io.Writer, only string) error {
	n, err := store.Network()
	if err != nil {
		return err
	}
	servers, err := store.Servers()
	if err != nil {
		return err
	}
	byID := map[string]Server{}
	for _, sv := range servers {
		byID[netID(sv)] = sv
	}
	var ids []string
	for id := range n.Members {
		if only == "" || id == only {
			ids = append(ids, id)
		}
	}
	sort.Strings(ids)
	p := NewPoller(store)
	failed := 0
	for _, id := range ids {
		sv, ok := byID[id]
		if !ok {
			fmt.Fprintf(out, "  %-12s not in servers.json any more: `fleet network %s off`\n", id, id)
			failed++
			continue
		}
		m := n.Members[id]
		peers := n.peersOf(id)
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		_, perr := p.post(ctx, sv, "/api/steady/fleet/network", map[string]any{
			"on": true, "self": map[string]any{"id": id, "name": m.Name, "test": m.Test}, "peers": peers,
		})
		cancel()
		if perr != nil {
			fmt.Fprintf(out, "  %-12s couldn't be told: %v\n", id, perr)
			failed++
			continue
		}
		fmt.Fprintf(out, "  %-12s told about %d other %s\n", id, len(peers), map[bool]string{true: "test server(s)", false: "practice(s)"}[m.Test])
	}
	store.Audit(actor(), "ssh", "network push", fmt.Sprintf("%d told, %d not", len(ids)-failed, failed))
	if failed > 0 {
		return fmt.Errorf("%d server(s) weren't told: run `fleet network push` again once they're back", failed)
	}
	return nil
}

func listNetwork(store *Store, out io.Writer) error {
	n, err := store.Network()
	if err != nil {
		return err
	}
	if len(n.Members) == 0 {
		fmt.Fprintln(out, "No servers in Steady's network yet: `fleet network <server> on` adds one.")
		return nil
	}
	var ids []string
	for id := range n.Members {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	for _, id := range ids {
		m := n.Members[id]
		kind := "live"
		if m.Test {
			kind = "test"
		}
		fmt.Fprintf(out, "  %-12s %-5s %-32s %s  (%d peers)\n", id, kind, m.Name, m.URL, len(n.peersOf(id)))
	}
	return nil
}
