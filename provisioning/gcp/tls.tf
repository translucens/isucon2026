locals {
  use_external_tls = nonsensitive(var.tls_certificate != "" && var.tls_private_key != "")

  shared_tls_teams = [
    for n in local.team_numbers : local.teams[tostring(n)]
    if !contains(var.independent_tls_teams, n)
  ]

  independent_tls_teams = {
    for n in local.team_numbers : tostring(n) => local.teams[tostring(n)]
    if contains(var.independent_tls_teams, n) && !local.use_external_tls
  }
}

resource "tls_private_key" "router_shared" {
  count = !local.use_external_tls && length(local.shared_tls_teams) > 0 ? 1 : 0

  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "router_shared" {
  count = !local.use_external_tls && length(local.shared_tls_teams) > 0 ? 1 : 0

  private_key_pem = tls_private_key.router_shared[0].private_key_pem

  subject {
    common_name = local.shared_tls_teams[0].domain
  }

  dns_names = flatten([
    for t in local.shared_tls_teams : [t.domain, "*.${t.domain}"]
  ])

  validity_period_hours = 24 * 365

  allowed_uses = [
    "digital_signature",
    "key_encipherment",
    "server_auth",
  ]
}

resource "tls_private_key" "router_independent" {
  for_each = local.independent_tls_teams

  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "router_independent" {
  for_each = local.independent_tls_teams

  private_key_pem = tls_private_key.router_independent[each.key].private_key_pem

  subject {
    common_name = each.value.domain
  }

  dns_names = [
    each.value.domain,
    "*.${each.value.domain}",
  ]

  validity_period_hours = 24 * 365

  allowed_uses = [
    "digital_signature",
    "key_encipherment",
    "server_auth",
  ]
}

locals {
  team_tls = {
    for k, t in local.teams : k => {
      certificate = local.use_external_tls ? var.tls_certificate : (
        t.independent_tls ? tls_self_signed_cert.router_independent[k].cert_pem : tls_self_signed_cert.router_shared[0].cert_pem
      )
      private_key = local.use_external_tls ? var.tls_private_key : (
        t.independent_tls ? tls_private_key.router_independent[k].private_key_pem : tls_private_key.router_shared[0].private_key_pem
      )
    }
  }
}

check "tls_pair" {
  assert {
    condition     = (var.tls_certificate == "") == (var.tls_private_key == "")
    error_message = "tls_certificate and tls_private_key must either both be set or both be empty."
  }
}
