package contestcheck

import (
	"testing"

	networkconnectivity "google.golang.org/api/networkconnectivity/v1"
)

func goodSnapshot() Snapshot {
	s := Snapshot{Self: "1001", Instances: []Instance{}}
	for i := 1; i <= 5; i++ {
		inst := Instance{
			ID:             "100" + string(rune('0'+i)),
			Number:         i,
			VPC:            "projects/p/global/networks/data-vpc",
			DataVPC:        "projects/p/global/networks/data-vpc",
			AZ:             "asia-northeast1-a",
			State:          "running",
			Type:           "c4-highcpu-2",
			AMI:            "projects/p/global/images/service",
			InterfaceCount: 1,
			VolumeCount:    1,
		}
		if i == 5 {
			inst.VPC = "projects/p/global/networks/public-vpc"
			inst.DataVPC = "projects/p/global/networks/data-vpc"
			inst.AMI = "projects/p/global/images/router"
			inst.InterfaceCount = 2
		}
		s.Instances = append(s.Instances, inst)
	}
	return s
}

func TestValidateTopologyAndResourceDrift(t *testing.T) {
	baseline := goodSnapshot()
	current := goodSnapshot()
	if failures := Compare(baseline, current); len(failures) != 0 {
		t.Fatal(failures)
	}
	current.Instances[3].DataVPC = "projects/p/global/networks/other-vpc"
	if len(Compare(baseline, current)) == 0 {
		t.Fatal("mixed Data VPC passed")
	}
	current = goodSnapshot()
	current.Instances[4].VPC = current.Instances[4].DataVPC
	if len(Topology(current)) == 0 {
		t.Fatal("router with identical public and data VPC passed")
	}
	current = goodSnapshot()
	current.Instances[2].Type = "c4-highcpu-4"
	if len(Compare(baseline, current)) == 0 {
		t.Fatal("resource change passed")
	}
	current = goodSnapshot()
	current.Instances = current.Instances[:4]
	if len(Compare(baseline, current)) == 0 {
		t.Fatal("missing router passed")
	}
	current = goodSnapshot()
	current.Router = map[string]string{"tc": "changed"}
	if len(Compare(baseline, current)) == 0 {
		t.Fatal("routing change passed")
	}
}

func TestNormalizeRuntimeIgnoresCountersButNotDelay(t *testing.T) {
	a := []byte(`[{"kind":"netem","options":{"delay":100},"bytes":10,"packets":1,"refcnt":2}]`)
	b := []byte(`[{"kind":"netem","options":{"delay":100},"bytes":20,"packets":2,"refcnt":3}]`)
	x, err := NormalizeRuntime(a)
	if err != nil {
		t.Fatal(err)
	}
	y, _ := NormalizeRuntime(b)
	if x != y {
		t.Fatal("counters changed baseline")
	}
	z, _ := NormalizeRuntime([]byte(`[{"kind":"netem","options":{"delay":0}}]`))
	if x == z {
		t.Fatal("delay not checked")
	}
}

func TestRouterFirewallRestrictionChangesFailEvenWithSameGCEType(t *testing.T) {
	b := goodSnapshot()
	c := goodSnapshot()
	b.Instances[4].Interfaces = "nic-public-and-data"
	c.Instances[4].Interfaces = "modified-nic"
	if len(Compare(b, c)) == 0 {
		t.Fatal("router NIC modification passed")
	}
}

func TestNFTCounterHandlesDoNotMaskChangedRules(t *testing.T) {
	a, _ := NormalizeRuntime([]byte(`{"nftables":[{"rule":{"family":"inet","table":"isureal_router","handle":11,"expr":[{"counter":{"packets":1,"bytes":5}},{"accept":null}]}}]}`))
	b, _ := NormalizeRuntime([]byte(`{"nftables":[{"rule":{"family":"inet","table":"isureal_router","handle":99,"expr":[{"counter":{"packets":9,"bytes":50}},{"accept":null}]}}]}`))
	if a != b {
		t.Fatal("reboot/counters changed rules")
	}
	c, _ := NormalizeRuntime([]byte(`{"nftables":[{"rule":{"family":"inet","table":"isureal_router","expr":[{"drop":null}]}}]}`))
	if a == c {
		t.Fatal("modified rule passed")
	}
}

func TestGCPResourceSetsIgnoreAPIOrdering(t *testing.T) {
	a := canonicalSet([]string{`{"firewalls":[{"name":"fw-a"},{"name":"fw-b"}]}`})
	b := canonicalSet([]string{`{"firewalls":[{"name":"fw-b"},{"name":"fw-a"}]}`})
	if a != b {
		t.Fatal("GCP response order changed the resource baseline")
	}
}

func TestNormalizeImageRef(t *testing.T) {
	got := NormalizeImageRef("https://www.googleapis.com/compute/v1/projects/p/global/images/isucon-1")
	if got != "projects/p/global/images/isucon-1" {
		t.Fatalf("got %q", got)
	}
}

func TestMatchImageRef(t *testing.T) {
	if !IsImageFamilyRef("projects/isucon2026/global/images/family/isucon2026-problem-server") {
		t.Fatal("expected family ref to be recognized")
	}
	if IsImageFamilyRef("projects/isucon2026/global/images/isucon2026-problem-server-20261001") {
		t.Fatal("concrete image ref must not be treated as family ref")
	}
	actual := "https://www.googleapis.com/compute/v1/projects/isucon2026/global/images/isucon2026-problem-server-20261001"
	family := "projects/isucon2026/global/images/family/isucon2026-problem-server"
	if !MatchImageRef(actual, "", "projects/isucon2026/global/images/isucon2026-problem-server-20261001") {
		t.Fatal("concrete image ref should match")
	}
	if !MatchImageRef(actual, family, "https://www.googleapis.com/compute/v1/projects/isucon2026/global/images/family/isucon2026-problem-server") {
		t.Fatal("matching image family ref should pass")
	}
	if MatchImageRef(actual, family, "projects/isucon2026/global/images/family/other-family") {
		t.Fatal("mismatched image family ref must fail")
	}
	if MatchImageRef(actual, "", "projects/isucon2026/global/images/family/isucon2026-problem-server") {
		t.Fatal("family ref without resolved ImageFamily must fail")
	}
}

func TestNormalizeGCEStateAndStoppedOrCrossZoneTopology(t *testing.T) {
	if got := normalizeGCEState("RUNNING"); got != "running" {
		t.Fatalf("RUNNING -> %q", got)
	}
	if got := normalizeGCEState("TERMINATED"); got != "stopped" {
		t.Fatalf("TERMINATED -> %q, want stopped", got)
	}
	if got := normalizeGCEState("STOPPED"); got != "stopped" {
		t.Fatalf("STOPPED -> %q, want stopped", got)
	}

	stopped := goodSnapshot()
	stopped.Instances[1].State = normalizeGCEState("TERMINATED")
	if failures := Topology(stopped); len(failures) == 0 {
		t.Fatal("stopped (TERMINATED) instance passed Topology")
	}

	crossZone := goodSnapshot()
	crossZone.Instances[2].AZ = "asia-northeast1-b"
	if failures := Topology(crossZone); len(failures) == 0 {
		t.Fatal("cross-zone instance passed Topology")
	}
}

func TestPolicyBasedRouteAndForwardingRuleNormalization(t *testing.T) {
	if got := normalizeNetworkRef("https://www.googleapis.com/compute/v1/projects/p/global/networks/data"); got != "projects/p/global/networks/data" {
		t.Fatalf("normalizeNetworkRef = %q", got)
	}
	pbrA := marshalPolicyBasedRoute(&networkconnectivity.PolicyBasedRoute{
		Name:         "projects/123/locations/global/policyBasedRoutes/isucon2026-server-hairpin",
		Network:      "projects/p/global/networks/data",
		Priority:     100,
		NextHopIlbIp: "192.168.10.20",
		Filter: &networkconnectivity.Filter{
			ProtocolVersion: "IPV4",
			IpProtocol:      "ALL",
			SrcRange:        "192.168.0.0/21",
			DestRange:       "192.168.0.0/21",
		},
		VirtualMachine: &networkconnectivity.VirtualMachine{Tags: []string{"isucon-server"}},
	})
	pbrB := marshalPolicyBasedRoute(&networkconnectivity.PolicyBasedRoute{
		Name:         "projects/123/locations/global/policyBasedRoutes/isucon2026-server-hairpin",
		Network:      "projects/p/global/networks/data",
		Priority:     100,
		NextHopIlbIp: "192.168.10.99",
		Filter: &networkconnectivity.Filter{
			ProtocolVersion: "IPV4",
			IpProtocol:      "ALL",
			SrcRange:        "192.168.0.0/21",
			DestRange:       "192.168.0.0/21",
		},
		VirtualMachine: &networkconnectivity.VirtualMachine{Tags: []string{"isucon-server"}},
	})
	if pbrA == pbrB {
		t.Fatal("Policy-Based Route next_hop_ilb_ip change was not captured")
	}
	b := goodSnapshot()
	c := goodSnapshot()
	b.Routes = canonicalSet([]string{pbrA})
	c.Routes = canonicalSet([]string{pbrB})
	if failures := Compare(b, c); len(failures) == 0 {
		t.Fatal("Policy-Based Route drift passed Compare")
	}
}
