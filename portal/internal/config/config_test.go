package config

import (
	"strings"
	"testing"
)

func TestDiscordCallbackPathValidation(t *testing.T) {
	for _, path := range []string{"/auth/discord/complete", "https://example.com/callback", "/auth/github/callback"} {
		t.Run(path, func(t *testing.T) {
			t.Setenv("ISUXPORTAL_DISCORD_CALLBACK_PATH", path)
			_, err := Load()
			if err == nil || !strings.Contains(err.Error(), "ISUXPORTAL_DISCORD_CALLBACK_PATH") {
				t.Fatalf("invalid callback path %q: error=%v", path, err)
			}
		})
	}
}

func TestContestLinks(t *testing.T) {
	for _, tt := range []struct {
		name, terms, rules string
	}{
		{"defaults", "", ""},
		{"overrides", "https://example.com/terms", "https://example.com/rules"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			t.Setenv("ISUXPORTAL_TERMS_URL", tt.terms)
			t.Setenv("ISUXPORTAL_RULES_URL", tt.rules)
			cfg, err := Load()
			if err != nil {
				t.Fatal(err)
			}
			wantTerms, wantRules := tt.terms, tt.rules
			if tt.name == "defaults" {
				wantTerms = "https://isucon.net/archives/59967038.html"
				wantRules = "https://isucon.net/archives/59966826.html"
			}
			if cfg.TermsURL != wantTerms {
				t.Errorf("TermsURL = %q, want %q", cfg.TermsURL, wantTerms)
			}
			if cfg.RulesURL != wantRules {
				t.Errorf("RulesURL = %q, want %q", cfg.RulesURL, wantRules)
			}
		})
	}
}

func TestGitHubCallbackPathValidation(t *testing.T) {
	for _, path := range []string{"/complete/github", "https://example.com/callback", "/auth/discord/callback"} {
		t.Run(path, func(t *testing.T) {
			t.Setenv("ISUXPORTAL_GITHUB_CALLBACK_PATH", path)
			_, err := Load()
			if err == nil || !strings.Contains(err.Error(), "ISUXPORTAL_GITHUB_CALLBACK_PATH") {
				t.Fatalf("invalid callback path %q: error=%v", path, err)
			}
		})
	}
}

func TestGCPConfigDefaultsAndFallbacks(t *testing.T) {
	t.Setenv("GCP_PROJECT", "")
	t.Setenv("GOOGLE_CLOUD_PROJECT", "fallback-proj")
	t.Setenv("GCP_REGION", "")
	t.Setenv("ISUXPORTAL_AVAILABILITY_ZONES", "")
	t.Setenv("ISUXPORTAL_AVATAR_BUCKET", "")
	t.Setenv("ISUXPORTAL_AVATAR_GCS_BUCKET", "gcs-avatars")
	t.Setenv("ISUXPORTAL_TEST_IMAGE", "")
	t.Setenv("ISUXPORTAL_TEST_AMI_ID", "legacy-test-image")
	t.Setenv("ISUXPORTAL_CONTEST_IMAGE", "projects/p/global/images/contest")
	t.Setenv("ISUXPORTAL_ROUTER_IMAGE", "projects/p/global/images/router")

	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.GCPProject != "fallback-proj" {
		t.Errorf("GCPProject = %q, want fallback-proj", cfg.GCPProject)
	}
	if cfg.GCPRegion != "asia-northeast1" {
		t.Errorf("GCPRegion = %q, want asia-northeast1", cfg.GCPRegion)
	}
	if strings.Join(cfg.AvailabilityZones, ",") != "asia-northeast1-a,asia-northeast1-b,asia-northeast1-c" {
		t.Errorf("AvailabilityZones = %v", cfg.AvailabilityZones)
	}
	if cfg.AvatarBucketName != "gcs-avatars" {
		t.Errorf("AvatarBucketName = %q, want gcs-avatars", cfg.AvatarBucketName)
	}
	if cfg.TestImage != "legacy-test-image" {
		t.Errorf("TestImage = %q, want legacy-test-image", cfg.TestImage)
	}
	if cfg.ContestImage != "projects/p/global/images/contest" || cfg.RouterImage != "projects/p/global/images/router" {
		t.Errorf("images = %q, %q", cfg.ContestImage, cfg.RouterImage)
	}

	t.Setenv("GCP_PROJECT", "primary-proj")
	t.Setenv("ISUXPORTAL_AVAILABILITY_ZONES", "asia-northeast1-a, asia-northeast1-b")
	t.Setenv("ISUXPORTAL_AVATAR_BUCKET", "primary-avatars")
	t.Setenv("ISUXPORTAL_TEST_IMAGE", "projects/p/global/images/envcheck")
	cfg, err = Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.GCPProject != "primary-proj" || cfg.AvatarBucketName != "primary-avatars" || cfg.TestImage != "projects/p/global/images/envcheck" {
		t.Errorf("primary overrides failed: %+v", cfg)
	}
	if strings.Join(cfg.AvailabilityZones, ",") != "asia-northeast1-a,asia-northeast1-b" {
		t.Errorf("custom AvailabilityZones = %v", cfg.AvailabilityZones)
	}
}
