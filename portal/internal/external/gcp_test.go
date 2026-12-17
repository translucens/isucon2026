package external

import (
	"context"
	"strings"
	"testing"

	"cloud.google.com/go/compute/apiv1/computepb"
	"google.golang.org/protobuf/proto"
)

func TestExtractGCEInstance(t *testing.T) {
	server := &computepb.Instance{
		Id:     proto.Uint64(1234567890123456789),
		Status: proto.String("RUNNING"),
		Labels: map[string]string{
			"project":             "isucon2026",
			"role":                "contestant",
			"isucon_team_id":      "42",
			"isucon_instance_num": "1",
		},
		NetworkInterfaces: []*computepb.NetworkInterface{
			{
				NetworkIP: proto.String("192.168.1.10"),
				AccessConfigs: []*computepb.AccessConfig{
					{NatIP: proto.String("203.0.113.1")},
				},
			},
		},
	}
	got, ok := extractGCEInstance(server)
	if !ok {
		t.Fatal("expected server instance to parse")
	}
	if got.InstanceID != "1234567890123456789" || got.TeamID != 42 || got.Number != 1 || got.PrivateIPAddress != "192.168.1.10" || got.PublicIPAddress != "203.0.113.1" || got.State != "running" {
		t.Fatalf("unexpected server: %+v", got)
	}

	router := &computepb.Instance{
		Id:     proto.Uint64(9876543210),
		Status: proto.String("RUNNING"),
		Labels: map[string]string{
			"project":             "isucon2026",
			"role":                "router",
			"isucon_team_id":      "42",
			"isucon_instance_num": "5",
		},
		Metadata: &computepb.Metadata{
			Items: []*computepb.Items{
				{Key: proto.String("isucon-benchmark-host"), Value: proto.String("app.team42-gcp.127.0.0.1.nip.io")},
			},
		},
		NetworkInterfaces: []*computepb.NetworkInterface{
			{
				NetworkIP: proto.String("192.168.11.10"),
				AccessConfigs: []*computepb.AccessConfig{
					{NatIP: proto.String("203.0.113.5")},
				},
			},
			{
				NetworkIP: proto.String("192.168.10.10"),
			},
		},
	}
	gotRouter, ok := extractGCEInstance(router)
	if !ok {
		t.Fatal("expected router instance to parse")
	}
	if gotRouter.InstanceID != "9876543210" || gotRouter.PrivateIPAddress != "192.168.10.10" || gotRouter.PublicIPAddress != "203.0.113.5" || gotRouter.BenchmarkHost != "app.team42-gcp.127.0.0.1.nip.io" {
		t.Fatalf("unexpected router: %+v", gotRouter)
	}

	stopped := &computepb.Instance{
		Id:     proto.Uint64(555),
		Status: proto.String("TERMINATED"),
		Labels: map[string]string{"isucon_team_id": "42", "isucon_instance_num": "2"},
	}
	gotStopped, ok := extractGCEInstance(stopped)
	if !ok || gotStopped.State != "stopped" {
		t.Fatalf("expected TERMINATED -> stopped, got %+v ok=%v", gotStopped, ok)
	}

	invalid := &computepb.Instance{
		Id:     proto.Uint64(1),
		Status: proto.String("RUNNING"),
		Labels: map[string]string{"isucon_team_id": "42", "isucon_instance_num": "9"},
	}
	if _, ok := extractGCEInstance(invalid); ok {
		t.Fatal("instance number 9 must be ignored")
	}
}

func TestGCPTestModePresignAvatarUpload(t *testing.T) {
	g, err := NewGCP(context.Background(), "proj", "asia-northeast1", "", true)
	if err != nil {
		t.Fatal(err)
	}
	u, err := g.PresignAvatarUpload(context.Background(), "my-bucket", "avatars/abc")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(u, "https://storage.googleapis.com/my-bucket/avatars/abc?") {
		t.Fatalf("unexpected test-mode presign URL: %q", u)
	}
	if err := g.Close(); err != nil {
		t.Fatalf("Close on test-mode GCP client failed: %v", err)
	}
	var nilGCP *GCP
	if err := nilGCP.Close(); err != nil {
		t.Fatalf("Close on nil GCP client failed: %v", err)
	}
}

func TestBuildContestantInstanceFilter(t *testing.T) {
	got, err := buildContestantInstanceFilter("isucon2026")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	want := `labels.project="isucon2026" AND (labels.role="contestant" OR labels.role="router")`
	if got != want {
		t.Fatalf("filter = %q, want %q", got, want)
	}

	for _, bad := range []string{
		"",
		`isucon2026" OR labels.role="admin`,
		"UPPERCASE",
		"has space",
		"has.dot",
		strings.Repeat("a", 64),
	} {
		if _, err := buildContestantInstanceFilter(bad); err == nil {
			t.Errorf("expected invalid GCE project label %q to be rejected", bad)
		}
	}
}
