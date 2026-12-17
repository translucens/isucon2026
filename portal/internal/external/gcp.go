package external

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"

	compute "cloud.google.com/go/compute/apiv1"
	"cloud.google.com/go/compute/apiv1/computepb"
	"cloud.google.com/go/compute/metadata"
	"cloud.google.com/go/storage"
	"google.golang.org/api/iterator"
	"google.golang.org/protobuf/proto"
)

var gceLabelValuePattern = regexp.MustCompile(`^[a-z0-9_-]{1,63}$`)

// GCP bundles GCS signed-URL generation (FR-REG-7) and GCE instance sync (FR-J).
// The job queue uses PostgreSQL (internal/job.DBQueue).
type GCP struct {
	Project            string
	Region             string
	SignServiceAccount string
	TestMode           bool

	storageClient   *storage.Client
	instancesClient *compute.InstancesClient
}

func NewGCP(ctx context.Context, project, region, signServiceAccount string, testMode bool) (*GCP, error) {
	if project == "" && !testMode && metadata.OnGCE() {
		if id, err := metadata.ProjectIDWithContext(ctx); err == nil {
			project = id
		}
	}
	g := &GCP{
		Project:            project,
		Region:             region,
		SignServiceAccount: signServiceAccount,
		TestMode:           testMode,
	}
	if testMode {
		return g, nil
	}
	sc, err := storage.NewClient(ctx)
	if err != nil {
		return nil, err
	}
	ic, err := compute.NewInstancesRESTClient(ctx)
	if err != nil {
		sc.Close()
		return nil, err
	}
	g.storageClient = sc
	g.instancesClient = ic
	return g, nil
}

// Close releases underlying GCS and GCE API clients.
func (g *GCP) Close() error {
	if g == nil {
		return nil
	}
	var errs []error
	if g.storageClient != nil {
		if err := g.storageClient.Close(); err != nil {
			errs = append(errs, err)
		}
	}
	if g.instancesClient != nil {
		if err := g.instancesClient.Close(); err != nil {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}

// PresignAvatarUpload generates a 600-second V4 signed PUT URL for GCS avatar upload.
func (g *GCP) PresignAvatarUpload(ctx context.Context, bucket, key string) (string, error) {
	if g.TestMode && g.storageClient == nil {
		return fmt.Sprintf("https://storage.googleapis.com/%s/%s?X-Goog-Algorithm=GOOG4-RSA-SHA256&X-Goog-Expires=600&X-Goog-Signature=test-mode",
			url.PathEscape(bucket), strings.TrimPrefix(key, "/")), nil
	}
	if g.storageClient == nil {
		return "", fmt.Errorf("gcs client not initialized")
	}
	opts := &storage.SignedURLOptions{
		Method:  http.MethodPut,
		Expires: time.Now().Add(600 * time.Second),
		Scheme:  storage.SigningSchemeV4,
	}
	if g.SignServiceAccount != "" {
		opts.GoogleAccessID = g.SignServiceAccount
	}
	return g.storageClient.Bucket(bucket).SignedURL(key, opts)
}

// GCEInstance represents a labeled GCE contestant or router instance for SyncContestantInstancesJob.
type GCEInstance struct {
	InstanceID       string
	TeamID           int64
	Number           int64
	PrivateIPAddress string
	PublicIPAddress  string
	State            string
	BenchmarkHost    string
}

func buildContestantInstanceFilter(projectLabel string) (string, error) {
	projectLabel = strings.TrimSpace(projectLabel)
	if !gceLabelValuePattern.MatchString(projectLabel) {
		return "", fmt.Errorf("invalid GCE project label %q", projectLabel)
	}
	return fmt.Sprintf(`labels.project=%s AND (labels.role="contestant" OR labels.role="router")`, strconv.Quote(projectLabel)), nil
}

// ListContestantInstances enumerates GCE instances labeled with project and role=contestant/router.
func (g *GCP) ListContestantInstances(ctx context.Context, projectLabel string) ([]GCEInstance, error) {
	if g.instancesClient == nil {
		return nil, fmt.Errorf("gce client not initialized")
	}
	if g.Project == "" {
		return nil, fmt.Errorf("GCP_PROJECT is not configured")
	}
	filter, err := buildContestantInstanceFilter(projectLabel)
	if err != nil {
		return nil, err
	}
	it := g.instancesClient.AggregatedList(ctx, &computepb.AggregatedListInstancesRequest{
		Project: g.Project,
		Filter:  proto.String(filter),
	})
	var out []GCEInstance
	for {
		pair, err := it.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return nil, err
		}
		for _, inst := range pair.Value.GetInstances() {
			if parsed, ok := extractGCEInstance(inst); ok {
				out = append(out, parsed)
			}
		}
	}
	return out, nil
}

func extractGCEInstance(inst *computepb.Instance) (GCEInstance, bool) {
	if inst == nil {
		return GCEInstance{}, false
	}
	state := NormalizeGCEState(inst.GetStatus())
	if state == "" {
		return GCEInstance{}, false
	}
	labels := inst.GetLabels()
	teamID, _ := strconv.ParseInt(labels["isucon_team_id"], 10, 64)
	number, _ := strconv.ParseInt(labels["isucon_instance_num"], 10, 64)
	if teamID <= 0 || number <= 0 || number > 5 {
		return GCEInstance{}, false
	}
	out := GCEInstance{
		InstanceID: strconv.FormatUint(inst.GetId(), 10),
		TeamID:     teamID,
		Number:     number,
		State:      state,
	}
	// GCE labels disallow dots, so isucon-benchmark-host lives in instance metadata.
	if md := inst.GetMetadata(); md != nil {
		for _, item := range md.GetItems() {
			if item.GetKey() == "isucon-benchmark-host" {
				out.BenchmarkHost = strings.TrimSpace(item.GetValue())
			}
		}
	}
	nics := inst.GetNetworkInterfaces()
	if len(nics) > 0 {
		if acs := nics[0].GetAccessConfigs(); len(acs) > 0 {
			out.PublicIPAddress = acs[0].GetNatIP()
		}
		if number != 5 {
			out.PrivateIPAddress = nics[0].GetNetworkIP()
		}
	}
	if number == 5 && len(nics) > 1 {
		out.PrivateIPAddress = nics[1].GetNetworkIP()
	}
	return out, true
}

// NormalizeGCEState maps GCE instance status values to canonical lowercase states.
func NormalizeGCEState(status string) string {
	switch strings.ToUpper(strings.TrimSpace(status)) {
	case "RUNNING":
		return "running"
	case "TERMINATED", "STOPPED":
		return "stopped"
	case "PROVISIONING", "STAGING":
		return "pending"
	case "STOPPING", "SUSPENDING", "REPAIRING":
		return "stopping"
	default:
		return strings.ToLower(strings.TrimSpace(status))
	}
}
