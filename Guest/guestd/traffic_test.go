package main

import "testing"

func TestConntrackLinesBecomeFlowsFromClientToServer(t *testing.T) {
	text := "tcp      6 431999 ESTABLISHED src=172.20.0.5 dst=172.20.0.3 sport=40112 dport=5432 packets=12 bytes=2000 src=172.20.0.3 dst=172.20.0.5 sport=5432 dport=40112 packets=10 bytes=3000 [ASSURED] mark=0 use=1\n" +
		"udp      17 29 src=10.0.0.1 dst=10.0.0.2 sport=53 dport=53 packets=1 bytes=60 src=10.0.0.2 dst=10.0.0.1 sport=53 dport=53 packets=1 bytes=60 mark=0 use=1\n" +
		"conntrack v1.4.8 (conntrack-tools): 2 flow entries have been shown.\n"
	flows := parseConntrack(text)
	if len(flows) != 1 {
		t.Fatalf("flux : %d", len(flows))
	}
	got := flows[0]
	if got.Source != "172.20.0.5" || got.Destination != "172.20.0.3" || got.Port != 5432 || got.SourcePort != 40112 || got.Bytes != 5000 || got.State != "ESTABLISHED" {
		t.Fatalf("flux lu : %+v", got)
	}
}
