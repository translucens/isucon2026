locals {
  app_http_port      = 80
  router_status_port = 18081
  public_vpc_mtu     = 1460
  data_vpc_mtu       = 8896
  iap_cidr           = "35.235.240.0/20"
  health_check_cidrs = ["35.191.0.0/16", "130.211.0.0/22"]
  image_project      = var.image_project_id != "" ? var.image_project_id : var.project_id
  router_disk_type   = var.disk_type != "" ? var.disk_type : var.router_disk_type

  common_labels = {
    project    = "isucon2026"
    managed_by = "terraform"
  }

  default_service_image = var.service_image != "" ? var.service_image : data.google_compute_image.service[0].self_link
  default_router_image  = var.router_image != "" ? var.router_image : data.google_compute_image.router[0].self_link

  # Keep in sync with provisioning/scripts/router_network.py (tested by test_router_network.py).
  router_cloud_init_config        = "network: {config: disabled}\nupdates: {network: {when: [boot-new-instance]}}\n"
  router_data_reconfigure_path    = "/var/lib/cloud/scripts/per-boot/isucon-router-data0"
  router_data_reconfigure_script  = "#!/bin/sh\nif [ -e /sys/class/net/data0 ]; then networkctl reconfigure data0; fi\n"
  router_data_link_service_path   = "/etc/systemd/system/isucon-router-data-link.service"
  router_data_link_service_unit   = "[Unit]\nDescription=Reconfigure ISUCON router data0 static netplan link\nAfter=systemd-networkd.service cloud-final.service\nWants=systemd-networkd.service\n\n[Service]\nType=oneshot\nExecStart=/bin/sh -c 'if [ -e /sys/class/net/data0 ]; then networkctl reconfigure data0; fi'\n\n[Install]\nWantedBy=cloud-init.target\n"
  router_network_script_path      = "/usr/local/sbin/isucon-router-network"
  router_tls_certificate_path     = "/etc/isucon/haproxy/tls/server.pem"
  router_guest_agent_lockdown_cfg = "[Accounts]\ndeprovision_remove = false\n\n[Daemons]\naccounts_daemon = false\n"
  router_sshd_lockdown_cfg        = "AuthorizedKeysCommand none\nAuthorizedKeysCommandUser nobody\n"

  server_specs = [
    { id = "app1", index = 1, region = "asia", is_database = false },
    { id = "app2", index = 2, region = "europe", is_database = false },
    { id = "app3", index = 3, region = "america", is_database = false },
    { id = "db1", index = 4, region = null, is_database = true },
  ]

  team_numbers = [for n in range(1, var.team_count + 1) : n]

  # Team n (1-based) uses 192.168.(16*(n-1)+k).0/24:
  # k = 1..4 for servers (covered by 192.168.(16*(n-1)).0/21),
  # 10 for Router data NIC (nic1 = .10, next-hop ILB VIP = .20),
  # 11 for Router public NIC (nic0 = .10).
  teams = {
    for n in local.team_numbers : tostring(n) => {
      number                    = n
      key                       = tostring(n)
      prefix                    = "team${n}"
      domain                    = "team${n}-gcp.127.0.0.1.nip.io"
      app_hostname              = "app.team${n}-gcp.127.0.0.1.nip.io"
      server_supernet_cidr      = "192.168.${16 * (n - 1)}.0/21"
      router_data_subnet_cidr   = "192.168.${16 * (n - 1) + 10}.0/24"
      router_data_ip            = "192.168.${16 * (n - 1) + 10}.10"
      router_data_ilb_ip        = "192.168.${16 * (n - 1) + 10}.20"
      router_data_gateway       = "192.168.${16 * (n - 1) + 10}.1"
      router_public_subnet_cidr = "192.168.${16 * (n - 1) + 11}.0/24"
      router_public_ip          = "192.168.${16 * (n - 1) + 11}.10"
      database_ip               = "192.168.${16 * (n - 1) + 4}.10"
      instances_enabled         = !contains(var.disabled_instance_teams, n)
      stopped                   = contains(var.stopped_teams, n)
      independent_tls           = contains(var.independent_tls_teams, n)
      guard_enabled             = contains(var.guard_teams, n) && !contains(var.guard_stopped_teams, n)
      guard_stopped             = contains(var.guard_stopped_teams, n)
      early_jpeg_enabled        = contains(var.early_jpeg_teams, n)
      protected_database        = contains(var.protected_database_teams, n)
      portal_team_id            = lookup(var.portal_team_ids, tostring(n), null)
      service_image             = try(var.team_images[tostring(n)].service_image, local.default_service_image)
      router_image              = try(var.team_images[tostring(n)].router_image, local.default_router_image)
      router_machine_type       = lookup(var.team_router_machine_types, tostring(n), var.router_machine_type)
      servers = {
        for s in local.server_specs : s.id => {
          id          = s.id
          index       = s.index
          region      = s.region
          is_database = s.is_database
          subnet_cidr = "192.168.${16 * (n - 1) + s.index}.0/24"
          service_ip  = "192.168.${16 * (n - 1) + s.index}.10"
          machine_type = coalesce(
            try(var.team_server_machine_types[tostring(n)][s.id], null),
            s.is_database ? var.database_machine_type : (s.region == "asia" ? var.asia_machine_type : var.service_machine_type),
          )
          min_cpu_platform = s.is_database ? var.database_min_cpu_platform : (s.region == "asia" ? var.asia_min_cpu_platform : var.service_min_cpu_platform)
          disk_type = var.disk_type != "" ? var.disk_type : (
            s.is_database ? var.database_disk_type : (s.region == "asia" ? var.asia_disk_type : var.service_disk_type)
          )
          disk_size_gb = s.is_database ? var.database_disk_size_gb : var.service_disk_size_gb
        }
      }
    }
  }

  enabled_teams = {
    for k, t in local.teams : k => t if t.instances_enabled
  }

  team_servers = merge([
    for k, t in local.teams : {
      for s in local.server_specs : "${t.prefix}-${s.id}" => {
        team_key           = k
        team_number        = t.number
        prefix             = t.prefix
        server_id          = s.id
        index              = s.index
        region             = s.region
        is_database        = s.is_database
        subnet_cidr        = t.servers[s.id].subnet_cidr
        service_ip         = t.servers[s.id].service_ip
        machine_type       = t.servers[s.id].machine_type
        min_cpu_platform   = t.servers[s.id].min_cpu_platform
        disk_type          = t.servers[s.id].disk_type
        disk_size_gb       = t.servers[s.id].disk_size_gb
        is_hyperdisk       = startswith(t.servers[s.id].disk_type, "hyperdisk-")
        database_ip        = t.database_ip
        router_data_ip     = t.router_data_ip
        service_image      = t.service_image
        instances_enabled  = t.instances_enabled
        stopped            = t.stopped
        guard_enabled      = t.guard_enabled
        guard_stopped      = t.guard_stopped
        early_jpeg_enabled = t.early_jpeg_enabled
        protected_database = t.protected_database
        portal_team_id     = t.portal_team_id
        tag                = "${t.prefix}-${s.id}"
        team_server_tag    = "${t.prefix}-server"
        ingress_cidrs = concat(
          ["${t.router_data_ip}/32"],
          [for peer in local.server_specs : t.servers[peer.id].subnet_cidr if peer.id != s.id],
        )
      }
    }
  ]...)

  enabled_team_servers = {
    for k, s in local.team_servers : k => s if s.instances_enabled
  }

  team_envcheck_json = {
    for k, t in local.teams : k => (
      t.portal_team_id == null ? "" : jsonencode({
        service_image = t.service_image
        router_image  = t.router_image
        types = [
          t.servers["app1"].machine_type,
          t.servers["app2"].machine_type,
          t.servers["app3"].machine_type,
          t.servers["db1"].machine_type,
          t.router_machine_type,
        ]
      })
    )
  }

  router_env = {
    for k, t in local.teams : k => "${join("\n", concat(
      [
        "ROUTER_PORTAL_ENDPOINT=http://127.0.0.1:18082",
        "ROUTER_TEAM_NUMBER=${t.number}",
        "ROUTER_STATUS_LISTEN_ADDRESS=0.0.0.0:${local.router_status_port}",
        "ROUTER_HTTP_LISTEN_ADDRESS=0.0.0.0:8080",
        "ROUTER_HTTPS_LISTEN_ADDRESS=0.0.0.0:443",
        "ROUTER_TLS_CERTIFICATE=${local.router_tls_certificate_path}",
        "ROUTER_UPSTREAM_PORT=${local.app_http_port}",
      ],
      flatten([
        for s in local.server_specs : [
          "ROUTER_${upper(s.id)}_SUBNET=${t.servers[s.id].subnet_cidr}",
          "ROUTER_${upper(s.id)}_REGION_LOCAL_IP=${t.router_data_ip}",
          "ROUTER_${upper(s.id)}_IP=${t.servers[s.id].service_ip}",
        ]
      ]),
    ))}\n"
  }

  router_control_env = {
    for k, t in local.teams : k => "${join("\n", [
      "ROUTER_CONTROL_TEAM_NUMBER=${t.number}",
      "ROUTER_CONTROL_LISTEN_ADDRESS=127.0.0.1:18082",
      "ROUTER_CONTROL_DEFAULT_COUNTRY=JP",
    ])}\n"
  }
}
