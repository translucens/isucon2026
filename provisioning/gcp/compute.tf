data "google_compute_image" "service" {
  count = var.service_image == "" ? 1 : 0

  family  = "isucon2026-problem-server"
  project = local.image_project
}

data "google_compute_image" "router" {
  count = var.router_image == "" ? 1 : 0

  family  = "isucon2026-router"
  project = local.image_project
}

resource "google_compute_instance" "router" {
  for_each = local.enabled_teams

  name                      = "isucon2026-${each.value.prefix}-router"
  machine_type              = each.value.router_machine_type
  min_cpu_platform          = var.router_min_cpu_platform != "" ? var.router_min_cpu_platform : null
  zone                      = var.zone
  can_ip_forward            = true
  allow_stopping_for_update = true
  desired_status            = each.value.stopped ? "TERMINATED" : "RUNNING"

  tags = [
    "isucon2026-router-public",
    "isucon2026-router-data",
    "${each.value.prefix}-router-data",
  ]

  labels = merge(
    local.common_labels,
    {
      team = tostring(each.value.number)
      role = "router"
    },
    each.value.portal_team_id != null ? {
      isucon_team_id      = tostring(each.value.portal_team_id)
      isucon_instance_num = "5"
    } : {},
  )

  boot_disk {
    auto_delete = true

    initialize_params {
      image = each.value.router_image
      size  = var.router_disk_size_gb
      type  = local.router_disk_type
    }
  }

  # nic0: Public VPC (HAProxy 443/8080 ingress + Cloud IAP SSH)
  network_interface {
    subnetwork = google_compute_subnetwork.router_public[each.key].id
    network_ip = each.value.router_public_ip

    access_config {
      nat_ip       = google_compute_address.router_public[each.key].address
      network_tier = "PREMIUM"
    }
  }

  # nic1: Data VPC (data0, MTU 8896, hairpin routing + tc/nftables shaping)
  network_interface {
    subnetwork = google_compute_subnetwork.router_data[each.key].id
    network_ip = each.value.router_data_ip
  }

  metadata = merge(
    {
      "enable-oslogin"         = "FALSE"
      "block-project-ssh-keys" = "true"
      user-data = templatefile("${path.module}/templates/router-user-data.yaml.tftpl", {
        router_data_ip                 = each.value.router_data_ip
        router_data_ilb_ip             = each.value.router_data_ilb_ip
        router_data_gateway            = each.value.router_data_gateway
        data_mtu                       = local.data_vpc_mtu
        server_subnet_cidrs            = [for s in local.server_specs : each.value.servers[s.id].subnet_cidr]
        health_check_cidrs             = local.health_check_cidrs
        router_status_port             = local.router_status_port
        router_env                     = local.router_env[each.key]
        router_control_env             = local.router_control_env[each.key]
        tls_pem                        = "${trimspace(local.team_tls[each.key].certificate)}\n${trimspace(local.team_tls[each.key].private_key)}\n"
        envcheck_json                  = local.team_envcheck_json[each.key]
        admin_ssh_public_keys          = lookup(var.team_admin_ssh_public_keys, each.key, [])
        router_cloud_init_config       = local.router_cloud_init_config
        router_data_reconfigure_path   = local.router_data_reconfigure_path
        router_data_reconfigure_script = local.router_data_reconfigure_script
        router_data_link_service_path  = local.router_data_link_service_path
        router_data_link_service_unit  = local.router_data_link_service_unit
        router_network_script_path     = local.router_network_script_path
        router_network_script          = file("${path.module}/../scripts/router_network.py")
        guest_agent_lockdown_config    = local.router_guest_agent_lockdown_cfg
        sshd_lockdown_config           = local.router_sshd_lockdown_cfg
      })
    },
    each.value.portal_team_id != null ? {
      "isucon-benchmark-host" = each.value.app_hostname
    } : {},
  )

  service_account {
    email  = google_service_account.instance.email
    scopes = ["cloud-platform"]
  }

  lifecycle {
    # Cloud-init user-data only runs on first boot; do not recreate existing Routers
    # when templates or shared certificates change.
    ignore_changes = [metadata["user-data"]]
  }
}

resource "google_compute_instance" "server" {
  for_each = local.enabled_team_servers

  name                      = "isucon2026-${each.key}"
  machine_type              = each.value.machine_type
  min_cpu_platform          = each.value.min_cpu_platform != "" ? each.value.min_cpu_platform : null
  zone                      = var.zone
  allow_stopping_for_update = true
  desired_status            = each.value.stopped ? "TERMINATED" : "RUNNING"
  deletion_protection       = each.value.is_database && each.value.protected_database

  tags = [
    "isucon2026-server",
    each.value.team_server_tag,
    each.value.tag,
  ]

  labels = merge(
    local.common_labels,
    {
      team = tostring(each.value.team_number)
      role = each.value.portal_team_id != null ? "contestant" : "problem-server"
    },
    each.value.portal_team_id != null ? {
      isucon_team_id      = tostring(each.value.portal_team_id)
      isucon_instance_num = tostring(each.value.index)
    } : {},
  )

  boot_disk {
    auto_delete = true

    initialize_params {
      image                  = each.value.service_image
      size                   = each.value.disk_size_gb
      type                   = each.value.disk_type
      provisioned_iops       = each.value.is_database && each.value.is_hyperdisk ? var.database_disk_iops : null
      provisioned_throughput = each.value.is_database && each.value.is_hyperdisk ? var.database_disk_throughput : null
    }
  }

  # Ephemeral external IPv4 is outbound-only; data_vpc firewalls block all
  # inbound internet traffic (except Cloud IAP SSH and optional ssh_cidrs).
  network_interface {
    subnetwork = google_compute_subnetwork.server[each.key].id
    network_ip = each.value.service_ip

    access_config {
      network_tier = "PREMIUM"
    }
  }

  metadata = {
    user-data = templatefile("${path.module}/templates/service-user-data.sh.tftpl", {
      is_database           = each.value.is_database
      region                = each.value.region
      database_ip           = each.value.database_ip
      ssh_public_keys       = lookup(var.team_ssh_public_keys, each.value.team_key, [])
      admin_ssh_public_keys = lookup(var.team_admin_ssh_public_keys, each.value.team_key, [])
      guard_enabled         = each.value.guard_enabled
      guard_stopped         = each.value.guard_stopped
      early_jpeg_enabled    = each.value.early_jpeg_enabled
      early_jpeg_script     = file("${path.module}/templates/early-jpeg.sh")
      envcheck_json         = local.team_envcheck_json[each.value.team_key]
    })
  }

  service_account {
    email  = google_service_account.instance.email
    scopes = ["cloud-platform"]
  }

  depends_on = [google_network_connectivity_policy_based_route.server_hairpin]
}
