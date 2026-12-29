# Ansible

Active playbooks:

- `Playbooks/proxmox-lxc.yml` — bootstrap Proxmox LXCs for Docker/Swarm (`make bootstrap ENV=dev`).
- `Playbooks/pihole.yml` — configure Pi-hole DNS wildcards (`make pihole ENV=dev`).
- `Playbooks/update/` — rolling package updates.
- `rke2/site.yaml` — RKE2 cluster bootstrap with `rke2/inventory/hosts.ini`.

Legacy playbooks, roles, inventories and RKE2 helper scripts are archived under
`archive/ansible-legacy/` and are not part of the documented workflow.
