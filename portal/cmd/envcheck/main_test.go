package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func validEnvironment() environment {
	e := environment{InstanceID: "1001", PublicIP: "203.0.113.1"}
	for n := 1; n <= 5; n++ {
		typ := envcheckTypes[n-1]
		e.Instances = append(e.Instances, instance{
			ID:             fmt.Sprintf("100%d", n),
			Name:           fmt.Sprintf("isucon2026-envcheck-%03d", n),
			Type:           typ,
			Image:          "https://www.googleapis.com/compute/v1/projects/isucon2026/global/images/isucon2026-envcheck",
			Zone:           "asia-northeast1-a",
			State:          "running",
			VolumeSize:     10,
			VolumeType:     "hyperdisk-balanced",
			VolumeCount:    1,
			InterfaceCount: 1,
		})
	}
	return e
}

func TestValidateEnvironment(t *testing.T) {
	info := checkInfo{
		Image: "projects/isucon2026/global/images/isucon2026-envcheck",
		Zone:  "asia-northeast1-a",
	}
	for _, tc := range []struct {
		name   string
		mutate func(*environment)
	}{
		{"missing instance", func(e *environment) { e.Instances = e.Instances[:4] }},
		{"wrong type", func(e *environment) { e.Instances[0].Type = "e2-micro" }},
		{"duplicate name", func(e *environment) { e.Instances[1].Name = e.Instances[0].Name }},
		{"wrong image", func(e *environment) { e.Instances[0].Image = "projects/isucon2026/global/images/other" }},
		{"wrong zone", func(e *environment) { e.Instances[0].Zone = "asia-northeast1-b" }},
		{"stopped instance", func(e *environment) { e.Instances[0].State = normalizeState("TERMINATED") }},
		{"extra stopped instance", func(e *environment) {
			extra := e.Instances[0]
			extra.ID = "1006"
			extra.Name = "isucon2026-extra"
			extra.State = normalizeState("TERMINATED")
			e.Instances = append(e.Instances, extra)
		}},
		{"extra volume", func(e *environment) { e.Instances[0].VolumeCount = 2 }},
		{"wrong disk size", func(e *environment) { e.Instances[0].VolumeSize = 20 }},
		{"wrong disk type", func(e *environment) { e.Instances[0].VolumeType = "pd-standard" }},
		{"extra interface", func(e *environment) { e.Instances[0].InterfaceCount = 2 }},
		{"missing self", func(e *environment) { e.InstanceID = "9999" }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := validEnvironment()
			tc.mutate(&e)
			if len(validate(e, info)) == 0 {
				t.Fatal("invalid environment passed")
			}
		})
	}
	if got := normalizeState("TERMINATED"); got != "stopped" {
		t.Fatalf("normalizeState(TERMINATED) = %q, want stopped", got)
	}
	if failures := validate(validEnvironment(), info); len(failures) > 0 {
		t.Fatalf("valid environment: %v", failures)
	}
}

func TestValidateEnvironmentImageFamily(t *testing.T) {
	info := checkInfo{
		Image: "projects/isucon2026/global/images/family/isucon2026-envcheck",
		Zone:  "asia-northeast1-a",
	}
	e := validEnvironment()
	for i := range e.Instances {
		e.Instances[i].Image = "projects/isucon2026/global/images/isucon2026-envcheck-20261001"
		e.Instances[i].ImageFamily = "projects/isucon2026/global/images/family/isucon2026-envcheck"
	}
	if failures := validate(e, info); len(failures) > 0 {
		t.Fatalf("matching family failed: %v", failures)
	}
	e.Instances[0].ImageFamily = "projects/isucon2026/global/images/family/other"
	if failures := validate(e, info); len(failures) == 0 {
		t.Fatal("mismatched family passed")
	}
}

func TestPortalJSONRoundTrip(t *testing.T) {
	var received result
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/env_check_info":
			if r.URL.Query().Get("token") != "test-token" || r.URL.Query().Get("name") != "test-boot" {
				t.Error("invalid query")
			}
			json.NewEncoder(w).Encode(checkInfo{
				Image: "projects/isucon2026/global/images/isucon2026-envcheck",
				Zone:  "asia-northeast1-a",
				AMI:   "projects/isucon2026/global/images/isucon2026-envcheck",
				AZ:    "asia-northeast1-a",
			})
		case "/api/env_checks":
			if r.Method != http.MethodPost || r.Header.Get("Content-Type") != "application/json" {
				t.Error("expected JSON POST")
			}
			if err := json.NewDecoder(r.Body).Decode(&received); err != nil {
				t.Error(err)
			}
			w.WriteHeader(http.StatusNoContent)
		default:
			t.Error("unexpected endpoint")
			w.WriteHeader(404)
		}
	}))
	defer srv.Close()
	p := portal{client: srv.Client(), credentials: credentials{Host: strings.TrimPrefix(srv.URL, "https://"), Token: "test-token"}}
	info, err := p.info(context.Background(), "test-boot")
	if err != nil || info.expectedImage() != "projects/isucon2026/global/images/isucon2026-envcheck" {
		t.Fatalf("info: %+v %v", info, err)
	}
	want := result{Name: "test-boot", Passed: true, IPAddress: "203.0.113.1", Message: "ok", RawData: `{"instance_id":"1001"}`}
	if err := p.send(context.Background(), want); err != nil {
		t.Fatal(err)
	}
	if received.Token != "test-token" || received.Name != want.Name || !received.Passed || received.RawData != want.RawData {
		t.Fatalf("result: %+v", received)
	}
}
