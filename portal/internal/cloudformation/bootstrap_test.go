package cloudformation

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/isucon/isucon2026/portal/internal/config"
)

func TestRegistrationBootstrap(t *testing.T) {
	cmd := exec.Command("python3", "-m", "unittest", "discover", "-s", "tests")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("registration script: %v\n%s", err, out)
	}
	document, err := ContestTemplate(&config.Config{
		IsuconAdminSSHKeyPath: adminKey(t),
		PublicURLHost:         "portal.example",
		ContestImage:          "projects/isucon2026/global/images/isucon2026-problem-server",
		RouterImage:           "projects/isucon2026/global/images/isucon2026-router",
		CheckerSecret:         []byte("test"),
	}, 1, "asia-northeast1-a", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if strings.Count(document, "WantedBy=cloud-init.target") != 6 {
		t.Fatal("units ordered after cloud-final cannot hold multi-user.target open")
	}
	// Starting a unit ordered after cloud-final synchronously from runcmd deadlocks.
	if strings.Contains(document, "systemctl enable --now isucon-register.service") {
		t.Fatal("registration must start asynchronously from cloud-init")
	}
	if strings.Count(document, "After=network-online.target cloud-final.service") != 6 {
		t.Fatal("registration and Router setup must wait for cloud-init")
	}
	if strings.Count(document, "Restart=on-failure") != 6 {
		t.Fatal("IP and NIC initialization races must retry")
	}
}

func TestContestTemplateEmbedsConfiguredRouterImage(t *testing.T) {
	t.Setenv("ISUXPORTAL_ROUTER_IMAGE", "projects/isucon2026/global/images/isucon2026-router-2026")
	cfg, err := config.Load()
	if err != nil {
		t.Fatal(err)
	}
	cfg.IsuconAdminSSHKeyPath = adminKey(t)
	cfg.ContestImage = "projects/isucon2026/global/images/isucon2026-service-2026"
	cfg.CheckerSecret = []byte("test")
	document, err := ContestTemplate(cfg, 1, "asia-northeast1-a", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(document, `variable "router_image"`) {
		t.Fatal("Router image must not be a user-supplied variable")
	}
	if !strings.Contains(document, `image = "projects/isucon2026/global/images/isucon2026-router-2026"`) {
		t.Fatal("Router must use its configured image directly")
	}
	if !strings.Contains(document, `image = "projects/isucon2026/global/images/isucon2026-service-2026"`) {
		t.Fatal("app and database must keep their separate service image")
	}
}

// The image leaves isureal-guard disabled; like provisioning/gcp user-data, only apps start it.
func TestContestTemplateStartsGuardOnApps(t *testing.T) {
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
	for _, server := range []string{"app1", "app2", "app3", "db1"} {
		_, rest, ok := strings.Cut(document, `resource "google_compute_instance" "`+server+`" {`)
		if !ok {
			t.Fatalf("missing instance %s", server)
		}
		instance, _, _ := strings.Cut(rest, `output "`+server+`_public_ip"`)
		guard := strings.Index(instance, "- systemctl enable --now isureal-guard\n")
		if server == "db1" {
			if guard >= 0 {
				t.Error("the database must not run the guard")
			}
			continue
		}
		// The guard reads ISUREAL_DB_HOST from env.sh.
		if env := strings.Index(instance, "ISUREAL_DB_HOST=192.168.4.10"); env < 0 || guard < env {
			t.Errorf("%s must start the guard after configuring env.sh", server)
		}
	}
}

func TestContestRouterTwoVPCTopologyAndRoutes(t *testing.T) {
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
	_, router, ok := strings.Cut(document, `resource "google_compute_instance" "router" {`)
	if !ok {
		t.Fatal("missing router resource")
	}
	for _, want := range []string{
		"can_ip_forward = true",
		"subnetwork = google_compute_subnetwork.router_public.id",
		`network_ip = "192.168.11.10"`,
		"subnetwork = google_compute_subnetwork.router_data.id",
		`network_ip = "192.168.10.10"`,
	} {
		if !strings.Contains(router, want) {
			t.Errorf("Router missing %q", want)
		}
	}
	for _, want := range []string{
		`resource "google_project_service" "networkconnectivity"`,
		`resource "google_compute_region_health_check" "router_data_ilb"`,
		`resource "google_compute_instance_group" "router"`,
		`resource "google_compute_region_backend_service" "router_data_ilb"`,
		`resource "google_compute_forwarding_rule" "router_data_ilb"`,
		`allow_global_access   = true`,
		`ip_address            = "192.168.10.20"`,
		`resource "google_network_connectivity_policy_based_route" "server_hairpin"`,
		`src_range        = "192.168.0.0/21"`,
		`dest_range       = "192.168.0.0/21"`,
		`tags = ["isucon-server"]`,
		`resource "google_compute_firewall" "router_data_health_check"`,
		`"${google_compute_address.app1.address}/32"`,
		`"${google_compute_address.db1.address}/32"`,
	} {
		if !strings.Contains(document, want) {
			t.Errorf("contest template missing %q", want)
		}
	}
	if strings.Contains(document, `resource "google_compute_route"`) {
		t.Error("contest template must not create invalid /32 google_compute_route resources inside /24 subnets")
	}
	if strings.Count(document, `depends_on = [google_project_iam_member.envcheck_viewer, google_network_connectivity_policy_based_route.server_hairpin]`) != 4 {
		t.Error("all four contest servers must depend on the Policy-Based Route")
	}
}

func TestContestRouterSSHIsolation(t *testing.T) {
	cfg := &config.Config{
		IsuconAdminSSHKeyPath: adminKey(t),
		PublicURLHost:         "portal.example",
		ContestImage:          "projects/isucon2026/global/images/service",
		RouterImage:           "projects/isucon2026/global/images/router",
		CheckerSecret:         []byte("test"),
	}
	document, err := ContestTemplate(cfg, 1, "asia-northeast1-a", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	instance := func(id string) string {
		t.Helper()
		_, rest, ok := strings.Cut(document, `resource "google_compute_instance" "`+id+`" {`)
		if !ok {
			t.Fatalf("missing instance %s", id)
		}
		body, _, _ := strings.Cut(rest, `output "`+id+`_public_ip"`)
		return body
	}
	router := instance("router")
	for _, want := range []string{
		`enable-oslogin         = "FALSE"`,
		`block-project-ssh-keys = "true"`,
		"accounts_daemon = false",
		"AuthorizedKeysCommand none",
		"- name: isuadmin",
	} {
		if !strings.Contains(router, want) {
			t.Errorf("Router missing SSH lockdown setting: %s", want)
		}
	}
	for _, forbidden := range []string{"/api/ssh_public_keys", "/home/isucon/.ssh"} {
		if strings.Contains(router, forbidden) {
			t.Errorf("Router must not import contestant keys: %s", forbidden)
		}
	}
	for _, id := range []string{"app1", "app2", "app3", "db1"} {
		body := instance(id)
		if strings.Count(body, "/api/ssh_public_keys?token=") != 1 {
			t.Errorf("%s must import contestant keys exactly once", id)
		}
		if strings.Contains(body, "accounts_daemon = false") {
			t.Errorf("%s must not apply Router guest-agent lockdown", id)
		}
	}
}

func TestContestTemplateUsesRouterControl(t *testing.T) {
	cfg := &config.Config{
		IsuconAdminSSHKeyPath: adminKey(t),
		PublicURLHost:         "portal.example",
		ContestImage:          "projects/isucon2026/global/images/service",
		RouterImage:           "projects/isucon2026/global/images/router",
		CheckerSecret:         []byte("test"),
	}
	document, err := ContestTemplate(cfg, 7, "asia-northeast1-a", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"/etc/isucon/router-control.env",
		"ROUTER_CONTROL_TEAM_NUMBER=7",
		"ROUTER_CONTROL_LISTEN_ADDRESS=127.0.0.1:18082",
		"ROUTER_CONTROL_DEFAULT_COUNTRY=JP",
		"systemctl start isureal-router-control isureal-router isureal-haproxy",
		"app.team7-gcp.127.0.0.1.nip.io",
	} {
		if !strings.Contains(document, want) {
			t.Errorf("missing %q", want)
		}
	}
	for _, retired := range []string{"isureal-portal", "/etc/isucon/portal.env", "PORTAL_ROUTER_MODE", "PORTAL_WEB_DIR"} {
		if strings.Contains(document, retired) {
			t.Errorf("retired mock setting: %s", retired)
		}
	}
}

func findTerraform() string {
	for _, candidate := range []string{"/home/antigravity/.local/bin/terraform", "terraform"} {
		if path, err := exec.LookPath(candidate); err == nil {
			return path
		}
	}
	return ""
}

func TestRenderedTerraformTemplatesValidate(t *testing.T) {
	tf := findTerraform()
	if tf == "" {
		t.Skip("terraform binary not installed")
	}
	cfg := &config.Config{
		IsuconAdminSSHKeyPath: adminKey(t),
		PublicURLHost:         "portal.example",
		TestImage:             "projects/isucon2026/global/images/isucon2026-envcheck",
		ContestImage:          "projects/isucon2026/global/images/isucon2026-problem-server",
		RouterImage:           "projects/isucon2026/global/images/isucon2026-router",
		CheckerSecret:         []byte("test"),
	}
	pluginCache := os.Getenv("TF_PLUGIN_CACHE_DIR")
	if pluginCache == "" {
		pluginCache = filepath.Join(t.TempDir(), "plugin-cache")
		if err := os.MkdirAll(pluginCache, 0755); err != nil {
			t.Fatal(err)
		}
	}
	tfEnv := append(os.Environ(), "TF_PLUGIN_CACHE_DIR="+pluginCache)

	for _, tc := range []struct {
		name     string
		filename string
		render   func() (string, error)
		wants    []string
	}{
		{"test", "envcheck.tf", func() (string, error) { return TestTemplate(cfg, 42, "asia-northeast1-a", time.Now()) }, nil},
		{"contest", "contest.tf", func() (string, error) { return ContestTemplate(cfg, 42, "asia-northeast1-a", time.Now()) }, nil},
		{
			"test-family",
			"envcheck.tf",
			func() (string, error) {
				famCfg := *cfg
				famCfg.TestImage = "projects/isucon2026/global/images/family/isucon2026-envcheck"
				return TestTemplate(&famCfg, 42, "asia-northeast1-a", time.Now())
			},
			[]string{`data "google_compute_image" "envcheck"`, `image = data.google_compute_image.envcheck.self_link`},
		},
		{
			"contest-family",
			"contest.tf",
			func() (string, error) {
				famCfg := *cfg
				famCfg.ContestImage = "projects/isucon2026/global/images/family/isucon2026-problem-server"
				famCfg.RouterImage = "projects/isucon2026/global/images/family/isucon2026-router"
				return ContestTemplate(&famCfg, 42, "asia-northeast1-a", time.Now())
			},
			[]string{
				`data "google_compute_image" "service"`,
				`data "google_compute_image" "router"`,
				`image                  = data.google_compute_image.service.self_link`,
				`image = data.google_compute_image.router.self_link`,
				`"service_image":"${data.google_compute_image.service.self_link}"`,
				`"router_image":"${data.google_compute_image.router.self_link}"`,
			},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			doc, err := tc.render()
			if err != nil {
				t.Fatal(err)
			}
			for _, want := range tc.wants {
				if !strings.Contains(doc, want) {
					t.Errorf("rendered template missing %q", want)
				}
			}
			dir := t.TempDir()
			tfFile := filepath.Join(dir, tc.filename)
			if err := os.WriteFile(tfFile, []byte(doc), 0644); err != nil {
				t.Fatal(err)
			}
			fmtCmd := exec.Command(tf, "fmt", "-check", "-diff", dir)
			if out, err := fmtCmd.CombinedOutput(); err != nil {
				t.Errorf("terraform fmt -check failed:\n%s", out)
			}
			initCmd := exec.Command(tf, "-chdir="+dir, "init", "-backend=false", "-no-color")
			initCmd.Env = tfEnv
			if out, err := initCmd.CombinedOutput(); err != nil {
				t.Fatalf("terraform init failed: %v\n%s", err, out)
			}
			valCmd := exec.Command(tf, "-chdir="+dir, "validate", "-no-color")
			valCmd.Env = tfEnv
			if out, err := valCmd.CombinedOutput(); err != nil {
				t.Fatalf("terraform validate failed: %v\n%s", err, out)
			}
		})
	}
}
