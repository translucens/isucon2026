package main

import (
	"fmt"
	"testing"

	"github.com/isucon/isucon2026/portal/internal/contestcheck"
)

func TestInitialStateMustMatchDeclaredImagesAndTypes(t *testing.T) {
	cfg := []byte(`{"service_image":"projects/isucon2026/global/images/isucon2026-service","router_image":"projects/isucon2026/global/images/isucon2026-router","types":["c4-highcpu-2","c4-highcpu-2","c4-highcpu-2","c4-highcpu-2","c4-highcpu-2"]}`)
	s := contestcheck.Snapshot{Self: "1001"}
	types := []string{"c4-highcpu-2", "c4-highcpu-2", "c4-highcpu-2", "c4-highcpu-2", "c4-highcpu-2"}
	for n := 1; n <= 5; n++ {
		i := contestcheck.Instance{
			ID:             fmt.Sprintf("100%d", n),
			Number:         n,
			AMI:            "https://www.googleapis.com/compute/v1/projects/isucon2026/global/images/isucon2026-service",
			Type:           types[n-1],
			VPC:            "projects/isucon2026/global/networks/data-vpc",
			DataVPC:        "projects/isucon2026/global/networks/data-vpc",
			AZ:             "asia-northeast1-a",
			State:          "running",
			InterfaceCount: 1,
			VolumeCount:    1,
		}
		if n == 5 {
			i.AMI = "https://www.googleapis.com/compute/v1/projects/isucon2026/global/images/isucon2026-router"
			i.VPC = "projects/isucon2026/global/networks/public-vpc"
			i.DataVPC = "projects/isucon2026/global/networks/data-vpc"
			i.InterfaceCount = 2
		}
		s.Instances = append(s.Instances, i)
	}
	if err := verifyExpected(s, cfg); err != nil {
		t.Fatal(err)
	}
	s.Instances[4].AMI = "projects/isucon2026/global/images/unapproved"
	if err := verifyExpected(s, cfg); err == nil {
		t.Fatal("unapproved router image used as baseline")
	}
	s.Instances[4].AMI = "projects/isucon2026/global/images/isucon2026-router"
	s.Instances[1].Type = "c4-highcpu-8"
	if err := verifyExpected(s, cfg); err == nil {
		t.Fatal("changed type used as baseline")
	}
	if err := verifyExpected(s, []byte(`{}`)); err == nil {
		t.Fatal("empty declaration used as baseline")
	}
}

func TestInitialStateSupportsImageFamilyRefs(t *testing.T) {
	cfg := []byte(`{"service_image":"projects/isucon2026/global/images/family/isucon2026-problem-server","router_image":"projects/isucon2026/global/images/family/isucon2026-router","types":["c4-highcpu-2","c4-highcpu-2","c4-highcpu-2","c4-highcpu-2","c4-highcpu-2"]}`)
	s := contestcheck.Snapshot{Self: "1001"}
	for n := 1; n <= 5; n++ {
		i := contestcheck.Instance{
			ID:             fmt.Sprintf("100%d", n),
			Number:         n,
			AMI:            "https://www.googleapis.com/compute/v1/projects/isucon2026/global/images/isucon2026-problem-server-20261001",
			ImageFamily:    "projects/isucon2026/global/images/family/isucon2026-problem-server",
			Type:           "c4-highcpu-2",
			VPC:            "projects/isucon2026/global/networks/data-vpc",
			DataVPC:        "projects/isucon2026/global/networks/data-vpc",
			AZ:             "asia-northeast1-a",
			State:          "running",
			InterfaceCount: 1,
			VolumeCount:    1,
		}
		if n == 5 {
			i.AMI = "https://www.googleapis.com/compute/v1/projects/isucon2026/global/images/isucon2026-router-20261001"
			i.ImageFamily = "projects/isucon2026/global/images/family/isucon2026-router"
			i.VPC = "projects/isucon2026/global/networks/public-vpc"
			i.DataVPC = "projects/isucon2026/global/networks/data-vpc"
			i.InterfaceCount = 2
		}
		s.Instances = append(s.Instances, i)
	}
	if err := verifyExpected(s, cfg); err != nil {
		t.Fatal(err)
	}
	s.Instances[4].ImageFamily = "projects/isucon2026/global/images/family/wrong-router"
	if err := verifyExpected(s, cfg); err == nil {
		t.Fatal("mismatched router image family used as baseline")
	}
}
