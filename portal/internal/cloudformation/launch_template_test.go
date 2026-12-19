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
	document, err := ContestTemplate(cfg, 60001, "us-west1-a", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	cases := []struct {
		name           string
		machineType    string
		minCPUPlatform string
		diskType       string
		diskSize       string
	}{
		{"app1", "n1-custom-2-4096", "Intel Skylake", "pd-ssd", "60"},
		{"app2", "c4-highcpu-2", "", "hyperdisk-balanced", "60"},
		{"app3", "c4-highcpu-2", "", "hyperdisk-balanced", "60"},
		{"db1", "n1-custom-2-4096", "Intel Skylake", "pd-ssd", "200"},
		{"router", "c4-highcpu-4", "", "hyperdisk-balanced", "20"},
	}
	for _, tc := range cases {
		_, rest, ok := strings.Cut(document, `resource "google_compute_instance" "`+tc.name+`" {`)
		if !ok {
			t.Fatalf("missing %s", tc.name)
		}
		block, _, _ := strings.Cut(rest, "network_interface {")
		if !strings.Contains(block, `"`+tc.machineType+`"`) {
			t.Errorf("%s must use machine_type %s:\n%s", tc.name, tc.machineType, block)
		}
		if tc.minCPUPlatform != "" && !strings.Contains(block, `min_cpu_platform = "`+tc.minCPUPlatform+`"`) {
			t.Errorf("%s must set min_cpu_platform %q:\n%s", tc.name, tc.minCPUPlatform, block)
		}
		if !strings.Contains(block, `type  = "`+tc.diskType+`"`) {
			t.Errorf("%s must use %s boot disk:\n%s", tc.name, tc.diskType, block)
		}
		if !strings.Contains(block, "size  = "+tc.diskSize) {
			t.Errorf("%s boot disk must be %s GiB:\n%s", tc.name, tc.diskSize, block)
		}
	}
}
