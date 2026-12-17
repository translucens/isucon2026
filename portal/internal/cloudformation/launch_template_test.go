package cloudformation

import (
	"strings"
	"testing"
	"time"

	"github.com/isucon/isucon2026/portal/internal/config"
)

func TestContestServerHyperdiskConfiguration(t *testing.T) {
	cfg := &config.Config{
		IsuconAdminSSHKeyPath: adminKey(t),
		PublicURLHost:         "portal-dev.isucon.net",
		ContestImage:          "projects/isucon2026/global/images/service",
		RouterImage:           "projects/isucon2026/global/images/router",
		CheckerSecret:         []byte("test"),
	}
	document, err := ContestTemplate(cfg, 60001, "asia-northeast1-a", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"app1", "app2", "app3", "db1", "router"} {
		_, rest, ok := strings.Cut(document, `resource "google_compute_instance" "`+name+`" {`)
		if !ok {
			t.Fatalf("missing %s", name)
		}
		block, _, _ := strings.Cut(rest, "network_interface {")
		if !strings.Contains(block, `type                   = "hyperdisk-balanced"`) && !strings.Contains(block, `type  = "hyperdisk-balanced"`) {
			t.Errorf("%s must use hyperdisk-balanced boot disk", name)
		}
		if name == "db1" {
			if !strings.Contains(block, "provisioned_iops       = 6000") || !strings.Contains(block, "provisioned_throughput = 200") {
				t.Errorf("db1 must provision 6000 IOPS and 200 MiB/s throughput:\n%s", block)
			}
		} else if name == "router" {
			if !strings.Contains(block, "size  = 20") {
				t.Errorf("router boot disk must be 20 GiB:\n%s", block)
			}
		} else {
			if !strings.Contains(block, "size  = 60") {
				t.Errorf("%s boot disk must be 60 GiB:\n%s", name, block)
			}
		}
	}
}
