package contract_test

import (
	"encoding/base64"
	"encoding/json"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/isucon/isucon2026/portal/internal/cloudformation"
	"github.com/isucon/isucon2026/portal/internal/config"
	"github.com/isucon/isucon2026/portal/internal/token"
)

func cfnConfig(t *testing.T) *config.Config {
	t.Helper()
	key := filepath.Join(t.TempDir(), "admin")
	if out, err := exec.Command("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key).CombinedOutput(); err != nil {
		t.Fatalf("keygen: %v %s", err, out)
	}
	return &config.Config{
		IsuconAdminSSHKeyPath: key,
		PublicURLHost:         "portal.test.invalid",
		GCPRegion:             "us-west1",
		TestImage:             "projects/isucon2026/global/images/isucon2026-envcheck",
		ContestImage:          "projects/isucon2026/global/images/isucon2026-problem-server",
		RouterImage:           "projects/isucon2026/global/images/isucon2026-router",
		CheckerSecret:         checkerSecret(t),
		AvailabilityZones:     []string{"us-west1-a", "us-west1-b", "us-west1-c"},
		Timing: config.Timing{
			ContestStart: timePtr(time.Date(2026, 11, 25, 1, 0, 0, 0, time.UTC)),
			ContestEnd:   timePtr(time.Date(2026, 11, 25, 9, 0, 0, 0, time.UTC)),
		},
	}
}

func timePtr(t time.Time) *time.Time { return &t }

// FR-C-7 / FR-S-5: Terraform テンプレートにはゾーン・イメージ・portal_host と、
// base64(JSON) の portal_credentials（検証可能な checker token 入り）が埋まる。
func TestCloudFormationTemplateContract(t *testing.T) {
	cfg := cfnConfig(t)
	now := time.Date(2026, 8, 27, 0, 0, 0, 0, time.UTC)

	for _, tc := range []struct {
		name   string
		render func() (string, error)
		image  string
		expiry int64
	}{
		{
			name:   "test template",
			render: func() (string, error) { return cloudformation.TestTemplate(cfg, 42, "us-west1-b", now) },
			image:  "projects/isucon2026/global/images/isucon2026-envcheck",
			// test は contest_start 起点（非 staging）
			expiry: cfg.Timing.ContestStart.Unix(),
		},
		{
			name:   "contest template",
			render: func() (string, error) { return cloudformation.ContestTemplate(cfg, 42, "us-west1-b", now) },
			image:  "projects/isucon2026/global/images/isucon2026-problem-server",
			// contest は contest_end + 24h
			expiry: cfg.Timing.ContestEnd.Unix() + 24*60*60,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			template, err := tc.render()
			if err != nil {
				t.Fatal(err)
			}
			if !strings.Contains(template, `provider "google"`) {
				t.Error("template must be a GCP Terraform document")
			}
			if !strings.Contains(template, "us-west1-b") {
				t.Error("template must embed the availability zone")
			}
			if !strings.Contains(template, tc.image) {
				t.Errorf("template must embed image %s", tc.image)
			}
			if !strings.Contains(template, "portal.test.invalid") {
				t.Error("template must embed portal host")
			}

			creds := extractPortalCredentials(t, template)
			var decoded struct {
				Token string `json:"token"`
				Dev   bool   `json:"dev"`
				Host  string `json:"host"`
			}
			if err := json.Unmarshal(creds, &decoded); err != nil {
				t.Fatalf("portal_credentials must be base64(JSON): %v", err)
			}
			if decoded.Host != "portal.test.invalid" {
				t.Errorf("credentials host = %q", decoded.Host)
			}
			payload := token.VerifyChecker(cfg.CheckerSecret, decoded.Token)
			if payload == nil {
				t.Fatal("embedded checker token must verify")
			}
			if payload.TeamID != 42 {
				t.Errorf("token team_id = %d, want 42", payload.TeamID)
			}
			if payload.Expiry != tc.expiry {
				t.Errorf("token expiry = %d, want %d", payload.Expiry, tc.expiry)
			}
		})
	}
}

func TestCloudFormationTestTemplateRequiresImage(t *testing.T) {
	cfg := cfnConfig(t)
	cfg.TestImage = ""
	if _, err := cloudformation.TestTemplate(cfg, 1, "us-west1-a", time.Now()); err == nil {
		t.Error("test template without image must fail")
	}
}

func TestEnvCheckTemplateUsesISUCON2026(t *testing.T) {
	cfg := cfnConfig(t)
	template, err := cloudformation.TestTemplate(cfg, 42, "us-west1-b", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{"GCP Terraform for ISUCON2026 Environment Checks", `name         = "isucon2026-envcheck-001"`, `machine_type = "c4-highcpu-2"`} {
		if !strings.Contains(template, want) {
			t.Errorf("envcheck template must contain %q", want)
		}
	}
	if strings.Contains(strings.ToLower(template), "isucon14") {
		t.Error("envcheck template must not retain ISUCON14 branding")
	}
	for text, count := range map[string]int{
		`resource "google_compute_instance"`:                    5,
		`machine_type = "c4-highcpu-2"`:                         5,
		`resource "google_compute_address"`:                     5,
		"path: /opt/isucon-env-checker/portal_credentials.json": 5,
	} {
		if got := strings.Count(template, text); got != count {
			t.Errorf("%q count = %d, want %d", text, got, count)
		}
	}
	for _, name := range []string{"isucon2026-envcheck-001", "isucon2026-envcheck-002", "isucon2026-envcheck-003", "isucon2026-envcheck-004", "isucon2026-envcheck-005"} {
		if !strings.Contains(template, `"`+name+`"`) {
			t.Errorf("missing envcheck instance %s", name)
		}
	}
	for _, line := range strings.Split(template, "\n") {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "resource ") || strings.HasPrefix(trimmed, "output ") || strings.HasPrefix(trimmed, "description ") {
			for _, role := range []string{"app", "db", "router"} {
				if strings.Contains(strings.ToLower(line), role) {
					t.Errorf("envcheck template exposes role %q in %q", role, line)
				}
			}
		}
	}
}

func TestCloudFormationRequiresZone(t *testing.T) {
	cfg := cfnConfig(t)
	if _, err := cloudformation.ContestTemplate(cfg, 1, "", time.Now()); err == nil {
		t.Error("template without availability zone must fail")
	}
}

// extractPortalCredentials はテンプレート中の base64(JSON) を探して返す。
func extractPortalCredentials(t *testing.T, template string) []byte {
	t.Helper()
	for _, line := range strings.Split(template, "\n") {
		for _, word := range strings.Fields(strings.NewReplacer(`"`, " ", `'`, " ").Replace(line)) {
			if len(word) < 32 {
				continue
			}
			raw, err := base64.StdEncoding.DecodeString(word)
			if err != nil {
				continue
			}
			if strings.HasPrefix(string(raw), "{") && strings.Contains(string(raw), `"token"`) {
				return raw
			}
		}
	}
	t.Fatal("portal_credentials not found in template")
	return nil
}

func TestCloudFormationContestTemplateRequiresRouterImage(t *testing.T) {
	cfg := cfnConfig(t)
	cfg.RouterImage = "   "
	if _, err := cloudformation.ContestTemplate(cfg, 1, "us-west1-a", time.Now()); err == nil {
		t.Error("contest template without router image must fail")
	}
}

func TestContestTemplateProvides2026Topology(t *testing.T) {
	cfg := cfnConfig(t)
	document, err := cloudformation.ContestTemplate(cfg, 42, "us-west1-b", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	for text, count := range map[string]int{
		`resource "google_compute_instance"`:                        5,
		`resource "google_compute_address"`:                         5,
		`resource "google_compute_subnetwork"`:                      6,
		`resource "google_compute_route"`:                           0,
		`resource "google_compute_instance_group"`:                  1,
		`resource "google_compute_region_backend_service"`:          1,
		`resource "google_compute_forwarding_rule"`:                 1,
		`resource "google_network_connectivity_policy_based_route"`: 1,
		"path: /etc/systemd/system/isucon-register.service\n":       5,
		"systemctl enable --now --no-block isucon-register.service": 5,
	} {
		if got := strings.Count(document, text); got != count {
			t.Errorf("%q count = %d, want %d", text, got, count)
		}
	}
	for _, want := range []string{
		"GCP Terraform for ISUCON2026 Contest",
		`image = "projects/isucon2026/global/images/isucon2026-router"`,
		"can_ip_forward = true",
		"ROUTER_TEAM_NUMBER=42",
		"ROUTER_STATUS_LISTEN_ADDRESS=0.0.0.0:18081",
		"app.team42-gcp.127.0.0.1.nip.io",
		"ISUREAL_DB_HOST=192.168.4.10",
		`machine_type     = "n1-custom-2-4096"`,
		`min_cpu_platform = "Intel Skylake"`,
		`size  = 200`,
		`type  = "pd-ssd"`,
		`machine_type   = "c4-highcpu-4"`,
		`output "router_public_ip"`,
		"value = google_compute_address.router.address",
		`direction = "EGRESS"`,
		`"${google_compute_address.app1.address}/32"`,
		`"${google_compute_address.app2.address}/32"`,
		`"${google_compute_address.app3.address}/32"`,
		`"${google_compute_address.db1.address}/32"`,
		`ip_address            = "192.168.10.20"`,
		`allow_global_access   = true`,
		`src_range        = "192.168.0.0/21"`,
		`dest_range       = "192.168.0.0/21"`,
		"deny {",
	} {
		if !strings.Contains(document, want) {
			t.Errorf("missing %q", want)
		}
	}
	if strings.Contains(strings.ToLower(document), "isucon14") {
		t.Error("legacy template remains")
	}
}
