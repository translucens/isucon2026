// Package cloudformation generates self-contained GCP Terraform templates for
// participant envcheck and contest environments (FR-C-7 / FR-S-5).
// The package name is retained for cohesive imports across handlers and tests.
package cloudformation

import (
	"embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
	"text/template"
	"time"

	"golang.org/x/crypto/ssh"

	"github.com/isucon/isucon2026/portal/internal/config"
	"github.com/isucon/isucon2026/portal/internal/token"
)

//go:embed templates/*.tmpl files/*.py
var templatesFS embed.FS

var templates = template.Must(template.ParseFS(templatesFS, "templates/*.tmpl"))

type imageFamily struct {
	Project string
	Family  string
}

type params struct {
	TeamID            int64
	Zone              string
	Region            string
	Token             string
	PortalCredentials string
	PortalHost        string
	Image             string
	ImageFamily       *imageFamily
	RouterImage       string
	RouterImageFamily *imageFamily
	AdminSSHPublicKey string
}

func (p params) ServiceImageHCL() string {
	if p.ImageFamily != nil {
		return "data.google_compute_image.service.self_link"
	}
	return fmt.Sprintf("%q", p.Image)
}

func (p params) EnvCheckImageHCL() string {
	if p.ImageFamily != nil {
		return "data.google_compute_image.envcheck.self_link"
	}
	return fmt.Sprintf("%q", p.Image)
}

func (p params) RouterImageHCL() string {
	if p.RouterImageFamily != nil {
		return "data.google_compute_image.router.self_link"
	}
	return fmt.Sprintf("%q", p.RouterImage)
}

func (p params) ServiceImageJSON() string {
	if p.ImageFamily != nil {
		return "${data.google_compute_image.service.self_link}"
	}
	return p.Image
}

func (p params) RouterImageJSON() string {
	if p.RouterImageFamily != nil {
		return "${data.google_compute_image.router.self_link}"
	}
	return p.RouterImage
}

func parseImageFamily(ref, fallbackProject string) *imageFamily {
	trimmed := strings.TrimSpace(ref)
	trimmed = strings.TrimPrefix(trimmed, "https://www.googleapis.com/compute/v1/")
	trimmed = strings.TrimPrefix(trimmed, "/")
	if strings.HasPrefix(trimmed, "projects/") {
		parts := strings.Split(trimmed, "/")
		if len(parts) == 6 && parts[2] == "global" && parts[3] == "images" && parts[4] == "family" && parts[5] != "" {
			return &imageFamily{Project: parts[1], Family: parts[5]}
		}
		return nil
	}
	if strings.HasPrefix(trimmed, "global/images/family/") {
		fam := strings.TrimPrefix(trimmed, "global/images/family/")
		if fam != "" && !strings.Contains(fam, "/") && fallbackProject != "" {
			return &imageFamily{Project: fallbackProject, Family: fam}
		}
	}
	return nil
}

type envCheckInstance struct {
	ResourceID  string
	Number      string
	MachineType string
}

// EnvCheckInstances matches the production GCE defaults in provisioning/gcp:
// five c4-highcpu-2 instances with neutral naming so roles are not leaked.
func (params) EnvCheckInstances() []envCheckInstance {
	return []envCheckInstance{
		{"envcheck_001", "001", "c4-highcpu-2"},
		{"envcheck_002", "002", "c4-highcpu-2"},
		{"envcheck_003", "003", "c4-highcpu-2"},
		{"envcheck_004", "004", "c4-highcpu-2"},
		{"envcheck_005", "005", "c4-highcpu-2"},
	}
}

// TestTemplate renders the self-contained envcheck Terraform HCL file (envcheck.tf).
func TestTemplate(cfg *config.Config, teamID int64, zone string, now time.Time) (string, error) {
	if cfg.TestImage == "" {
		return "", errors.New("test image should be set to test")
	}
	expiry := testTokenExpiry(cfg, now)
	return render(cfg, "test.tf.tmpl", teamID, zone, cfg.TestImage, expiry)
}

// ContestTemplate renders the self-contained contest Terraform HCL file (contest.tf).
func ContestTemplate(cfg *config.Config, teamID int64, zone string, now time.Time) (string, error) {
	if strings.TrimSpace(cfg.RouterImage) == "" {
		return "", errors.New("router image should be set to contest")
	}
	expiry := contestTokenExpiry(cfg, now)
	return render(cfg, "contest.tf.tmpl", teamID, zone, cfg.ContestImage, expiry)
}

func render(cfg *config.Config, name string, teamID int64, zone, image string, expiry int64) (string, error) {
	if zone == "" {
		return "", errors.New("Availability Zone should be set to team")
	}
	key, err := os.ReadFile(cfg.IsuconAdminSSHKeyPath)
	if err != nil {
		return "", fmt.Errorf("administration SSH key: %w", err)
	}
	signer, err := ssh.ParsePrivateKey(key)
	if err != nil {
		return "", fmt.Errorf("administration SSH key: %w", err)
	}
	publicKey := strings.TrimSpace(string(ssh.MarshalAuthorizedKey(signer.PublicKey())))
	tok, err := token.CreateChecker(cfg.CheckerSecret, token.CheckerPayload{TeamID: teamID, Expiry: expiry})
	if err != nil {
		return "", err
	}
	credsJSON, err := json.Marshal(map[string]any{
		"token": tok,
		"dev":   cfg.CloudFormationStaging,
		"host":  cfg.PublicURLHost,
	})
	if err != nil {
		return "", err
	}
	var sb strings.Builder
	err = templates.ExecuteTemplate(&sb, name, params{
		TeamID:            teamID,
		Zone:              zone,
		Region:            regionFromZone(zone, cfg.GCPRegion),
		Token:             tok,
		PortalCredentials: base64.StdEncoding.EncodeToString(credsJSON),
		PortalHost:        cfg.PublicURLHost,
		Image:             image,
		ImageFamily:       parseImageFamily(image, cfg.GCPProject),
		RouterImage:       cfg.RouterImage,
		RouterImageFamily: parseImageFamily(cfg.RouterImage, cfg.GCPProject),
		AdminSSHPublicKey: publicKey,
	})
	return sb.String(), err
}

func regionFromZone(zone, fallback string) string {
	parts := strings.Split(zone, "-")
	if len(parts) >= 3 {
		return strings.Join(parts[:len(parts)-1], "-")
	}
	if fallback != "" {
		return fallback
	}
	return "asia-northeast1"
}

func testTokenExpiry(cfg *config.Config, now time.Time) int64 {
	if cfg.CloudFormationStaging {
		return now.Unix() + 24*60*60
	}
	if cfg.Timing.ContestStart != nil {
		return cfg.Timing.ContestStart.Unix()
	}
	return 0
}

func contestTokenExpiry(cfg *config.Config, now time.Time) int64 {
	if cfg.CloudFormationStaging {
		return now.Unix() + 60*60
	}
	if cfg.Timing.ContestEnd != nil {
		return cfg.Timing.ContestEnd.Unix() + 24*60*60
	}
	return 24 * 60 * 60
}
