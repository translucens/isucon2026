// envcheck verifies the participant's GCP environment and reports it to the portal.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	compute "cloud.google.com/go/compute/apiv1"
	"cloud.google.com/go/compute/apiv1/computepb"
	"cloud.google.com/go/compute/metadata"
	"google.golang.org/api/iterator"

	"github.com/isucon/isucon2026/portal/internal/contestcheck"
)

type credentials struct {
	Host  string `json:"host"`
	Token string `json:"token"`
}
type checkInfo struct {
	Image string `json:"image"`
	Zone  string `json:"zone"`
	AMI   string `json:"ami_id"`
	AZ    string `json:"az_id"`
}

func (c checkInfo) expectedImage() string {
	if c.Image != "" {
		return contestcheck.NormalizeImageRef(c.Image)
	}
	return contestcheck.NormalizeImageRef(c.AMI)
}

func (c checkInfo) expectedZone() string {
	if c.Zone != "" {
		return c.Zone
	}
	return c.AZ
}

type result struct {
	Token        string `json:"token"`
	Name         string `json:"name"`
	Passed       bool   `json:"passed"`
	IPAddress    string `json:"ip_address"`
	Message      string `json:"message"`
	AdminMessage string `json:"admin_message"`
	RawData      string `json:"raw_data"`
}
type instance struct {
	ID             string `json:"instance_id"`
	Name           string `json:"name"`
	Type           string `json:"machine_type"`
	Image          string `json:"image"`
	ImageFamily    string `json:"image_family,omitempty"`
	Zone           string `json:"zone"`
	State          string `json:"state"`
	VolumeCount    int    `json:"disk_count"`
	VolumeSize     int64  `json:"disk_size_gb"`
	VolumeType     string `json:"disk_type"`
	InterfaceCount int    `json:"interface_count"`
}
type environment struct {
	InstanceID string     `json:"instance_id"`
	PublicIP   string     `json:"public_ip"`
	Instances  []instance `json:"instances"`
}
type portal struct {
	client      *http.Client
	credentials credentials
}

func shortName(ref string) string {
	ref = strings.TrimSpace(ref)
	if idx := strings.LastIndex(ref, "/"); idx >= 0 {
		return ref[idx+1:]
	}
	return ref
}

func normalizeState(status string) string {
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

func (p portal) info(ctx context.Context, name string) (checkInfo, error) {
	q := url.Values{"token": {p.credentials.Token}, "name": {name}}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://"+p.credentials.Host+"/api/env_check_info?"+q.Encode(), nil)
	if err != nil {
		return checkInfo{}, errors.New("invalid portal host")
	}
	res, err := p.client.Do(req)
	if err != nil {
		return checkInfo{}, errors.New("portal info request failed")
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return checkInfo{}, fmt.Errorf("portal info HTTP %d", res.StatusCode)
	}
	var info checkInfo
	if err := json.NewDecoder(res.Body).Decode(&info); err != nil {
		return info, err
	}
	if info.expectedImage() == "" || info.expectedZone() == "" {
		return info, errors.New("portal image or zone is not configured")
	}
	return info, nil
}
func (p portal) send(ctx context.Context, r result) error {
	r.Token = p.credentials.Token
	body, err := json.Marshal(r)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://"+p.credentials.Host+"/api/env_checks", bytes.NewReader(body))
	if err != nil {
		return errors.New("invalid portal host")
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := p.client.Do(req)
	if err != nil {
		return errors.New("portal result request failed")
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusNoContent {
		return fmt.Errorf("portal result HTTP %d", res.StatusCode)
	}
	return nil
}

// envcheckTypes is the machine type of isucon2026-envcheck-001 … 005, matching
// EnvCheckInstances in portal/internal/cloudformation.
var envcheckTypes = [5]string{"c4-highcpu-2", "c4-highcpu-2", "c4-highcpu-2", "c4-highcpu-2", "c4-highcpu-2"}

func validate(e environment, info checkInfo) []string {
	var failures []string
	if len(e.Instances) != 5 {
		failures = append(failures, fmt.Sprintf("expected 5 instances, found %d", len(e.Instances)))
	}
	wantImage := info.expectedImage()
	wantZone := info.expectedZone()
	seen := map[string]bool{}
	foundSelf := false
	for _, i := range e.Instances {
		if i.ID == e.InstanceID {
			foundSelf = true
		}
		expectedType := ""
		for n := 1; n <= 5; n++ {
			if i.Name == fmt.Sprintf("isucon2026-envcheck-%03d", n) {
				expectedType = envcheckTypes[n-1]
			}
		}
		if expectedType == "" || seen[i.Name] {
			failures = append(failures, i.ID+": unexpected or duplicate name")
		}
		seen[i.Name] = true
		if i.Type != expectedType {
			failures = append(failures, i.ID+": unexpected machine type")
		}
		if !contestcheck.MatchImageRef(i.Image, i.ImageFamily, wantImage) || i.Zone != wantZone {
			failures = append(failures, i.ID+": unexpected image or zone")
		}
		if i.State != "running" {
			failures = append(failures, i.ID+": instance is not running")
		}
		if i.VolumeCount != 1 || i.VolumeSize != 10 || i.VolumeType != "hyperdisk-balanced" {
			failures = append(failures, i.ID+": expected one 10 GiB hyperdisk-balanced disk")
		}
		if i.InterfaceCount != 1 {
			failures = append(failures, i.ID+": expected one network interface")
		}
	}
	if !foundSelf {
		failures = append(failures, "reporting instance is not in the environment")
	}
	return failures
}

func resolveEnvcheckImageFamily(ctx context.Context, client *compute.ImagesClient, cache map[string]string, ref string) string {
	norm := contestcheck.NormalizeImageRef(ref)
	if fam, ok := cache[norm]; ok {
		return fam
	}
	parts := strings.Split(norm, "/")
	if len(parts) != 5 || parts[0] != "projects" || parts[2] != "global" || parts[3] != "images" || parts[4] == "" || parts[4] == "family" {
		cache[norm] = ""
		return ""
	}
	img, err := client.Get(ctx, &computepb.GetImageRequest{
		Project: parts[1],
		Image:   parts[4],
	})
	if err != nil || img.GetFamily() == "" {
		cache[norm] = ""
		return ""
	}
	fam := fmt.Sprintf("projects/%s/global/images/family/%s", parts[1], img.GetFamily())
	cache[norm] = fam
	return fam
}

func collect(ctx context.Context) (environment, error) {
	var e environment
	project, err := metadata.ProjectIDWithContext(ctx)
	if err != nil {
		return e, fmt.Errorf("gce project: %w", err)
	}
	zone, err := metadata.ZoneWithContext(ctx)
	if err != nil {
		return e, fmt.Errorf("gce zone: %w", err)
	}
	selfID, err := metadata.InstanceIDWithContext(ctx)
	if err != nil {
		return e, fmt.Errorf("gce instance id: %w", err)
	}
	selfName, err := metadata.InstanceNameWithContext(ctx)
	if err != nil {
		return e, fmt.Errorf("gce instance name: %w", err)
	}
	publicIP, err := metadata.ExternalIPWithContext(ctx)
	if err != nil {
		return e, fmt.Errorf("gce external ip: %w", err)
	}
	e.InstanceID = strings.TrimSpace(selfID)
	e.PublicIP = strings.TrimSpace(publicIP)

	instancesClient, err := compute.NewInstancesRESTClient(ctx)
	if err != nil {
		return e, err
	}
	defer instancesClient.Close()

	disksClient, err := compute.NewDisksRESTClient(ctx)
	if err != nil {
		return e, err
	}
	defer disksClient.Close()

	imagesClient, err := compute.NewImagesRESTClient(ctx)
	if err != nil {
		return e, err
	}
	defer imagesClient.Close()
	imageFamilies := map[string]string{}

	self, err := instancesClient.Get(ctx, &computepb.GetInstanceRequest{
		Project:  project,
		Zone:     zone,
		Instance: selfName,
	})
	if err != nil {
		return e, err
	}
	if len(self.GetNetworkInterfaces()) == 0 || self.GetNetworkInterfaces()[0].GetNetwork() == "" {
		return e, errors.New("reporting instance has no VPC")
	}
	vpc := self.GetNetworkInterfaces()[0].GetNetwork()

	it := instancesClient.AggregatedList(ctx, &computepb.AggregatedListInstancesRequest{
		Project: project,
	})
	for {
		pair, err := it.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return e, err
		}
		for _, v := range pair.Value.GetInstances() {
			inVPC := false
			for _, nic := range v.GetNetworkInterfaces() {
				if nic.GetNetwork() == vpc {
					inVPC = true
					break
				}
			}
			if !inVPC {
				continue
			}
			instZone := shortName(v.GetZone())
			i := instance{
				ID:             strconv.FormatUint(v.GetId(), 10),
				Name:           v.GetName(),
				Type:           shortName(v.GetMachineType()),
				Zone:           instZone,
				State:          normalizeState(v.GetStatus()),
				VolumeCount:    len(v.GetDisks()),
				InterfaceCount: len(v.GetNetworkInterfaces()),
			}
			if len(v.GetDisks()) == 1 {
				diskZone := instZone
				if diskZone == "" {
					diskZone = zone
				}
				disk, err := disksClient.Get(ctx, &computepb.GetDiskRequest{
					Project: project,
					Zone:    diskZone,
					Disk:    shortName(v.GetDisks()[0].GetSource()),
				})
				if err != nil {
					return e, err
				}
				i.Image = contestcheck.NormalizeImageRef(disk.GetSourceImage())
				i.ImageFamily = resolveEnvcheckImageFamily(ctx, imagesClient, imageFamilies, i.Image)
				i.VolumeSize = disk.GetSizeGb()
				i.VolumeType = shortName(disk.GetType())
			}
			e.Instances = append(e.Instances, i)
		}
	}
	return e, nil
}

func run(ctx context.Context, name string) error {
	f, err := os.Open("/opt/isucon-env-checker/portal_credentials.json")
	if err != nil {
		return err
	}
	defer f.Close()
	var creds credentials
	if err := json.NewDecoder(f).Decode(&creds); err != nil {
		return err
	}
	if creds.Host == "" || creds.Token == "" {
		return errors.New("portal credentials are incomplete")
	}
	p := portal{client: &http.Client{Timeout: 15 * time.Second}, credentials: creds}
	info, err := p.info(ctx, name)
	if err != nil {
		return err
	}
	e, err := collect(ctx)
	if err != nil {
		return fmt.Errorf("GCP environment: %w", err)
	}
	failures := validate(e, info)
	raw, err := json.Marshal(e)
	if err != nil {
		return err
	}
	r := result{Name: name, Passed: len(failures) == 0, IPAddress: e.PublicIP, RawData: string(raw), Message: "全てのチェックをパスしました"}
	if !r.Passed {
		r.Message = strings.Join(failures, "\n")
	}
	if err := p.send(ctx, r); err != nil {
		return err
	}
	fmt.Println(r.Message)
	if !r.Passed {
		return errors.New("environment check failed")
	}
	return nil
}

func main() {
	name := "test-ssh"
	if len(os.Args) == 2 && os.Args[1] == "boot" {
		name = "test-boot"
	} else if len(os.Args) > 1 {
		fmt.Fprintln(os.Stderr, "usage: isucon-env-checker [boot]")
		os.Exit(2)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	if err := run(ctx, name); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
