build {
  source "googlecompute.ubuntu" {
    name         = "problem-server"
    image_name   = "isucon2026-problem-server-${local.timestamp}"
    image_family = "isucon2026-problem-server"
    machine_type = var.problem_server_build_machine_type
    disk_size    = 60
    disk_type    = var.disk_type
    image_labels = {
      project = "isucon2026"
      role    = "problem-server"
    }
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  source "googlecompute.ubuntu" {
    name         = "router"
    image_name   = "isucon2026-router-${local.timestamp}"
    image_family = "isucon2026-router"
    machine_type = var.router_build_machine_type
    disk_size    = 20
    disk_type    = var.disk_type
    image_labels = {
      project = "isucon2026"
      role    = "router"
    }
  }

  provisioner "ansible" {
    only             = ["googlecompute.problem-server"]
    playbook_file    = "${path.root}/../ansible/problem-server.yml"
    groups           = ["problem_servers"]
    use_proxy        = false
    ansible_env_vars = ["ANSIBLE_CONFIG=${path.root}/../ansible/ansible.cfg"]
  }

  provisioner "ansible" {
    only             = ["googlecompute.router"]
    playbook_file    = "${path.root}/../ansible/router.yml"
    groups           = ["routers"]
    use_proxy        = false
    ansible_env_vars = ["ANSIBLE_CONFIG=${path.root}/../ansible/ansible.cfg"]
  }

  provisioner "shell" {
    inline = [
      "sudo cloud-init clean --logs",
      "sudo truncate -s 0 /etc/machine-id /home/ubuntu/.ssh/authorized_keys",
    ]
  }
}
