package cloudformation

import (
	"bytes"
	"compress/gzip"
	"encoding/base64"
	"encoding/json"
	"fmt"
)

// Each participant Terraform stack has its own VPCs, so private addresses do not
// depend on the portal team ID. Numbers 1–3 are apps, 4 is the database, and 5 is the Router.
type contestServer struct {
	Number                  int
	ID, Region, MachineType string
	MinCPUPlatform          string
	DiskType                string
	DiskSizeGB              int
}

func (params) ContestServers() []contestServer {
	return []contestServer{
		{1, "app1", "asia", "n1-custom-2-4096", "Intel Skylake", "pd-ssd", 60},
		{2, "app2", "europe", "c4-highcpu-2", "", "hyperdisk-balanced", 60},
		{3, "app3", "america", "c4-highcpu-2", "", "hyperdisk-balanced", 60},
		{4, "db1", "", "n1-custom-2-4096", "Intel Skylake", "pd-ssd", 200},
	}
}

func (p params) Registration(number int) string {
	b, _ := json.Marshal(map[string]any{"host": p.PortalHost, "token": p.Token, "number": number})
	return base64.StdEncoding.EncodeToString(b)
}

func (params) RegistrationScript() string { return compressedFile("files/register.py") }
func (params) RouterBootstrap() string    { return compressedFile("files/router-bootstrap.py") }

// cloud-init write_files decodes gz+b64 to keep embedded bootstrap scripts compact.
func compressedFile(name string) string {
	data, err := templatesFS.ReadFile(name)
	if err != nil {
		panic(err)
	}
	var buf bytes.Buffer
	writer := gzip.NewWriter(&buf)
	if _, err := writer.Write(data); err != nil {
		panic(err)
	}
	if err := writer.Close(); err != nil {
		panic(err)
	}
	return base64.StdEncoding.EncodeToString(buf.Bytes())
}

func (p params) AppHost() string { return fmt.Sprintf("app.team%d-gcp.127.0.0.1.nip.io", p.TeamID) }
