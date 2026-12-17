package contestcheck

import (
	"context"
	"encoding/json"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	compute "cloud.google.com/go/compute/apiv1"
	"cloud.google.com/go/compute/apiv1/computepb"
	"cloud.google.com/go/compute/metadata"
	"google.golang.org/api/iterator"
	networkconnectivity "google.golang.org/api/networkconnectivity/v1"
	"google.golang.org/protobuf/proto"
)

// NormalizeImageRef strips the Compute API URL prefix so full self_links and
// projects/<proj>/global/images/<name> references compare identically.
func NormalizeImageRef(ref string) string {
	ref = strings.TrimSpace(ref)
	ref = strings.TrimPrefix(ref, "https://www.googleapis.com/compute/v1/")
	ref = strings.TrimPrefix(ref, "/")
	return ref
}

func normalizeNetworkRef(ref string) string {
	ref = strings.TrimSpace(ref)
	ref = strings.TrimPrefix(ref, "https://www.googleapis.com/compute/v1/")
	ref = strings.TrimPrefix(ref, "/")
	return ref
}

// IsImageFamilyRef reports whether ref points to a GCE image family
// (projects/<project>/global/images/family/<family>).
func IsImageFamilyRef(ref string) bool {
	parts := strings.Split(NormalizeImageRef(ref), "/")
	return len(parts) == 6 && parts[0] == "projects" && parts[2] == "global" && parts[3] == "images" && parts[4] == "family" && parts[5] != ""
}

// MatchImageRef compares an instance's concrete source image (and optional
// resolved image family) against an expected concrete image or image family ref.
func MatchImageRef(actualImage, actualFamily, expected string) bool {
	want := NormalizeImageRef(expected)
	if want == "" {
		return false
	}
	if NormalizeImageRef(actualImage) == want {
		return true
	}
	if IsImageFamilyRef(want) && actualFamily != "" && NormalizeImageRef(actualFamily) == want {
		return true
	}
	return false
}

func parseConcreteImageRef(ref string) (project, image string, ok bool) {
	parts := strings.Split(NormalizeImageRef(ref), "/")
	if len(parts) == 5 && parts[0] == "projects" && parts[2] == "global" && parts[3] == "images" && parts[4] != "" && parts[4] != "family" {
		return parts[1], parts[4], true
	}
	return "", "", false
}

func resolveImageFamily(ctx context.Context, client *compute.ImagesClient, cache map[string]string, ref string) string {
	norm := NormalizeImageRef(ref)
	if fam, ok := cache[norm]; ok {
		return fam
	}
	proj, imgName, ok := parseConcreteImageRef(norm)
	if !ok {
		cache[norm] = ""
		return ""
	}
	img, err := client.Get(ctx, &computepb.GetImageRequest{
		Project: proj,
		Image:   imgName,
	})
	if err != nil || img.GetFamily() == "" {
		cache[norm] = ""
		return ""
	}
	fam := fmt.Sprintf("projects/%s/global/images/family/%s", proj, img.GetFamily())
	cache[norm] = fam
	return fam
}

func shortName(ref string) string {
	ref = strings.TrimSpace(ref)
	if idx := strings.LastIndex(ref, "/"); idx >= 0 {
		return ref[idx+1:]
	}
	return ref
}

func normalizeGCEState(status string) string {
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

func marshalPolicyBasedRoute(pbr *networkconnectivity.PolicyBasedRoute) string {
	var filter map[string]any
	if pbr.Filter != nil {
		filter = map[string]any{
			"protocol_version": pbr.Filter.ProtocolVersion,
			"ip_protocol":      pbr.Filter.IpProtocol,
			"src_range":        pbr.Filter.SrcRange,
			"dest_range":       pbr.Filter.DestRange,
		}
	}
	var tags []string
	if pbr.VirtualMachine != nil {
		tags = append([]string(nil), pbr.VirtualMachine.Tags...)
		sort.Strings(tags)
	}
	b, _ := json.Marshal(map[string]any{
		"kind":                  "policy_based_route",
		"name":                  shortName(pbr.Name),
		"network":               normalizeNetworkRef(pbr.Network),
		"priority":              pbr.Priority,
		"next_hop_ilb_ip":       pbr.NextHopIlbIp,
		"next_hop_other_routes": pbr.NextHopOtherRoutes,
		"filter":                filter,
		"tags":                  tags,
	})
	return string(b)
}

func marshalForwardingRule(fr *computepb.ForwardingRule) string {
	b, _ := json.Marshal(map[string]any{
		"kind":                  "forwarding_rule",
		"name":                  fr.GetName(),
		"region":                shortName(fr.GetRegion()),
		"network":               normalizeNetworkRef(fr.GetNetwork()),
		"subnetwork":            normalizeNetworkRef(fr.GetSubnetwork()),
		"ip_address":            fr.GetIPAddress(),
		"ip_protocol":           fr.GetIPProtocol(),
		"all_ports":             fr.GetAllPorts(),
		"allow_global_access":   fr.GetAllowGlobalAccess(),
		"load_balancing_scheme": fr.GetLoadBalancingScheme(),
		"backend_service":       normalizeNetworkRef(fr.GetBackendService()),
	})
	return string(b)
}

func CollectGCP(ctx context.Context) (Snapshot, error) {
	s := Snapshot{Version: 1, CapturedAt: time.Now().UTC()}

	project, err := metadata.ProjectIDWithContext(ctx)
	if err != nil {
		return s, fmt.Errorf("gce metadata project: %w", err)
	}
	zone, err := metadata.ZoneWithContext(ctx)
	if err != nil {
		return s, fmt.Errorf("gce metadata zone: %w", err)
	}
	selfID, err := metadata.InstanceIDWithContext(ctx)
	if err != nil {
		return s, fmt.Errorf("gce metadata instance id: %w", err)
	}
	selfName, err := metadata.InstanceNameWithContext(ctx)
	if err != nil {
		return s, fmt.Errorf("gce metadata instance name: %w", err)
	}
	publicIP, err := metadata.ExternalIPWithContext(ctx)
	if err != nil {
		return s, fmt.Errorf("gce metadata external ip: %w", err)
	}
	s.Self = strings.TrimSpace(selfID)
	s.PublicIP = strings.TrimSpace(publicIP)

	instancesClient, err := compute.NewInstancesRESTClient(ctx)
	if err != nil {
		return s, err
	}
	defer instancesClient.Close()

	disksClient, err := compute.NewDisksRESTClient(ctx)
	if err != nil {
		return s, err
	}
	defer disksClient.Close()

	imagesClient, err := compute.NewImagesRESTClient(ctx)
	if err != nil {
		return s, err
	}
	defer imagesClient.Close()
	imageFamilies := map[string]string{}

	routesClient, err := compute.NewRoutesRESTClient(ctx)
	if err != nil {
		return s, err
	}
	defer routesClient.Close()

	forwardingRulesClient, err := compute.NewForwardingRulesRESTClient(ctx)
	if err != nil {
		return s, err
	}
	defer forwardingRulesClient.Close()

	nccService, err := networkconnectivity.NewService(ctx)
	if err != nil {
		return s, err
	}

	firewallsClient, err := compute.NewFirewallsRESTClient(ctx)
	if err != nil {
		return s, err
	}
	defer firewallsClient.Close()

	self, err := instancesClient.Get(ctx, &computepb.GetInstanceRequest{
		Project:  project,
		Zone:     zone,
		Instance: selfName,
	})
	if err != nil {
		return s, err
	}
	s.Team = self.GetLabels()["isucon_team_id"]
	if s.Team == "" {
		return s, fmt.Errorf("missing isucon_team_id label")
	}

	vpcs := map[string]bool{}
	it := instancesClient.AggregatedList(ctx, &computepb.AggregatedListInstancesRequest{
		Project: project,
		Filter:  proto.String(fmt.Sprintf(`labels.isucon_team_id="%s"`, s.Team)),
	})
	for {
		pair, err := it.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return s, err
		}
		for _, v := range pair.Value.GetInstances() {
			instZone := shortName(v.GetZone())
			i := Instance{
				ID:    strconv.FormatUint(v.GetId(), 10),
				Name:  v.GetName(),
				AZ:    instZone,
				State: normalizeGCEState(v.GetStatus()),
				Type:  shortName(v.GetMachineType()),
			}
			i.Number, _ = strconv.Atoi(v.GetLabels()["isucon_instance_num"])

			metaSummary := map[string]string{}
			if md := v.GetMetadata(); md != nil {
				for _, item := range md.GetItems() {
					switch item.GetKey() {
					case "enable-oslogin", "block-project-ssh-keys", "isucon-benchmark-host":
						metaSummary[item.GetKey()] = item.GetValue()
					}
				}
			}
			tags := append([]string(nil), v.GetTags().GetItems()...)
			sort.Strings(tags)
			attrs, _ := json.Marshal(map[string]any{
				"can_ip_forward": v.GetCanIpForward(),
				"tags":           tags,
				"metadata":       metaSummary,
			})
			i.Attributes = string(attrs)

			interfaces := []string{}
			for idx, nic := range v.GetNetworkInterfaces() {
				netURL := nic.GetNetwork()
				subURL := nic.GetSubnetwork()
				if netURL != "" {
					vpcs[normalizeNetworkRef(netURL)] = true
				}
				if idx == 0 {
					i.VPC = netURL
					i.DataVPC = netURL
					i.Subnet = subURL
					i.PrivateIP = nic.GetNetworkIP()
				}
				if i.Number == 5 && idx == 1 {
					i.DataVPC = netURL
					i.Subnet = subURL
					i.PrivateIP = nic.GetNetworkIP()
				}
				acs := []map[string]any{}
				for _, ac := range nic.GetAccessConfigs() {
					acs = append(acs, map[string]any{
						"type":   ac.GetType(),
						"nat_ip": ac.GetNatIP(),
					})
				}
				b, _ := json.Marshal(map[string]any{
					"index":          idx,
					"network":        netURL,
					"subnetwork":     subURL,
					"ip":             nic.GetNetworkIP(),
					"stack_type":     nic.GetStackType(),
					"access_configs": acs,
				})
				interfaces = append(interfaces, string(b))
			}
			i.Interfaces = canonicalSet(interfaces)
			i.InterfaceCount = len(interfaces)

			volumes := []string{}
			for _, attached := range v.GetDisks() {
				diskName := shortName(attached.GetSource())
				diskZone := instZone
				if diskZone == "" {
					diskZone = zone
				}
				disk, err := disksClient.Get(ctx, &computepb.GetDiskRequest{
					Project: project,
					Zone:    diskZone,
					Disk:    diskName,
				})
				if err != nil {
					return s, err
				}
				srcImage := NormalizeImageRef(disk.GetSourceImage())
				if attached.GetBoot() {
					i.AMI = srcImage
					i.ImageFamily = resolveImageFamily(ctx, imagesClient, imageFamilies, srcImage)
				}
				b, _ := json.Marshal(map[string]any{
					"id":           strconv.FormatUint(disk.GetId(), 10),
					"device":       attached.GetDeviceName(),
					"boot":         attached.GetBoot(),
					"size":         disk.GetSizeGb(),
					"type":         shortName(disk.GetType()),
					"iops":         disk.GetProvisionedIops(),
					"throughput":   disk.GetProvisionedThroughput(),
					"auto_delete":  attached.GetAutoDelete(),
					"source_image": srcImage,
				})
				volumes = append(volumes, string(b))
			}
			i.Volumes = canonicalSet(volumes)
			i.VolumeCount = len(volumes)
			s.Instances = append(s.Instances, i)
		}
	}
	sort.Slice(s.Instances, func(i, j int) bool {
		if s.Instances[i].Number != s.Instances[j].Number {
			return s.Instances[i].Number < s.Instances[j].Number
		}
		return s.Instances[i].ID < s.Instances[j].ID
	})

	routes := []string{}
	routeIt := routesClient.List(ctx, &computepb.ListRoutesRequest{Project: project})
	for {
		r, err := routeIt.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return s, err
		}
		if !vpcs[normalizeNetworkRef(r.GetNetwork())] {
			continue
		}
		b, _ := json.Marshal(map[string]any{
			"name":        r.GetName(),
			"network":     normalizeNetworkRef(r.GetNetwork()),
			"dest_range":  r.GetDestRange(),
			"next_hop_ip": r.GetNextHopIp(),
			"next_hop_gw": r.GetNextHopGateway(),
			"priority":    r.GetPriority(),
			"tags":        r.GetTags(),
		})
		routes = append(routes, string(b))
	}

	pbrParent := fmt.Sprintf("projects/%s/locations/global", project)
	if err := nccService.Projects.Locations.Global.PolicyBasedRoutes.List(pbrParent).Pages(ctx, func(resp *networkconnectivity.ListPolicyBasedRoutesResponse) error {
		for _, pbr := range resp.PolicyBasedRoutes {
			if !vpcs[normalizeNetworkRef(pbr.Network)] {
				continue
			}
			routes = append(routes, marshalPolicyBasedRoute(pbr))
		}
		return nil
	}); err != nil {
		return s, fmt.Errorf("list policy-based routes: %w", err)
	}

	frIt := forwardingRulesClient.AggregatedList(ctx, &computepb.AggregatedListForwardingRulesRequest{
		Project: project,
	})
	for {
		pair, err := frIt.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return s, err
		}
		for _, fr := range pair.Value.GetForwardingRules() {
			if !vpcs[normalizeNetworkRef(fr.GetNetwork())] {
				continue
			}
			routes = append(routes, marshalForwardingRule(fr))
		}
	}
	s.Routes = canonicalSet(routes)

	firewalls := []string{}
	fwIt := firewallsClient.List(ctx, &computepb.ListFirewallsRequest{Project: project})
	for {
		fw, err := fwIt.Next()
		if err == iterator.Done {
			break
		}
		if err != nil {
			return s, err
		}
		if !vpcs[normalizeNetworkRef(fw.GetNetwork())] {
			continue
		}
		b, _ := json.Marshal(map[string]any{
			"name":               fw.GetName(),
			"network":            normalizeNetworkRef(fw.GetNetwork()),
			"direction":          fw.GetDirection(),
			"priority":           fw.GetPriority(),
			"disabled":           fw.GetDisabled(),
			"source_ranges":      fw.GetSourceRanges(),
			"destination_ranges": fw.GetDestinationRanges(),
			"source_tags":        fw.GetSourceTags(),
			"target_tags":        fw.GetTargetTags(),
			"allowed":            fw.GetAllowed(),
			"denied":             fw.GetDenied(),
		})
		firewalls = append(firewalls, string(b))
	}
	s.ACLs = canonicalSet(firewalls)
	return s, nil
}
