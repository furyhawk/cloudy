#!/usr/bin/env bash
#
# create-lxc-proxmox.sh - provision unprivileged Debian LXC containers on
# Proxmox VE for the Cloudy migration (Pi-hole + Docker/Swarm nodes).
#
# Typical usage (Proxmox reachable over SSH):
#   PVE_HOST=root@proxmox00 ./scripts/create-lxc-proxmox.sh --pihole
#   PVE_HOST=root@proxmox00 ./scripts/create-lxc-proxmox.sh --dev
#   PVE_HOST=root@proxmox01 ./scripts/create-lxc-proxmox.sh --prod-manager
#   PVE_HOST=root@proxmox01 ./scripts/create-lxc-proxmox.sh --prod-worker
#
# Run directly on the Proxmox host:
#   ./create-lxc-proxmox.sh --dev
#
# Upgrade an existing Debian 12 (bookworm) container to Debian 13 (trixie) in
# place; switches apt sources to trixie, runs the two-stage apt upgrade,
# autoremoves obsolete packages, and modernizes the sources format:
#   PVE_HOST=root@proxmox00 ./scripts/create-lxc-proxmox.sh --upgrade --dev
#
# The script is idempotent: existing containers are left untouched and only
# started when stopped. Use --upgrade to upgrade the OS in place, or --destroy
# to remove one.
#
# Requirements:
#   - Proxmox VE 8.x (pct, pvesm, pveam)
#   - Ceph RBD storage (`ceph_pool`) and a mounted CephFS storage (`cephfs`, usually
#     /mnt/pve/cephfs) for the default rootfs and /mnt/data mounts
#   - SSH access to the Proxmox host when PVE_HOST is used
#   - an SSH key pair; the public key is installed for root in the container

set -euo pipefail

if [[ -n "${BASH_SOURCE[0]:-}" && -e "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_PATH="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/$(basename -- "${BASH_SOURCE[0]}")"
else
  SCRIPT_PATH=""
fi
SCRIPT_NAME="$(basename -- "${SCRIPT_PATH:-create-lxc-proxmox.sh}")"

log() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!!\033[0m %s\n' "$*" >&2; }
die() {
  printf '\033[1;31mxxx\033[0m %s\n' "$*" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# configuration - every value can be overridden from the environment
# ---------------------------------------------------------------------------
PVE_HOST="${PVE_HOST:-}"                     # e.g. root@192.168.50.210 (remote mode)
PROFILE="dev"                                # dev | dev-worker | pihole | prod-manager | prod-worker

VMID="${VMID:-}"
LXC_NAME="${LXC_NAME:-}"
LXC_IP="${LXC_IP:-}"
IP_PREFIX="${IP_PREFIX:-192.168.50}"
CIDR="${CIDR:-24}"
GATEWAY="${GATEWAY:-192.168.50.1}"
BRIDGE="${BRIDGE:-vmbr0}"
VLAN_TAG="${VLAN_TAG:-}"
NAMESERVER="${NAMESERVER:-}"
SEARCHDOMAIN="${SEARCHDOMAIN:-}"
CORES="${CORES:-}"
MEMORY_MB="${MEMORY_MB:-}"
SWAP_MB="${SWAP_MB:-0}"
DISK_STORAGE="${DISK_STORAGE:-ceph_pool}"    # Proxmox storage for the rootfs (ceph_pool RBD, or local-lvm)
DISK_SIZE="${DISK_SIZE:-}"                   # GiB
FEATURES="${FEATURES:-}"
DATA_PATH="${DATA_PATH:-}"                   # CephFS host path (e.g. /mnt/pve/cephfs/cloudy-dev) or Proxmox volume for /mnt/data
MEDIA_PATH="${MEDIA_PATH:-}"                 # host path for /var/media (prod profiles default to /mnt/pve/media)
TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-local}"
TEMPLATE="${TEMPLATE:-}"
TEMPLATE_SERIES="${TEMPLATE_SERIES:-debian-13-standard}"
LXC_TAG="${LXC_TAG:-cloudy}"
SSH_KEY="${SSH_KEY:-${HOME}/.ssh/id_rsa.pub}"
SSH_PUBKEY="${SSH_PUBKEY:-}"
FORCE="${FORCE:-0}"

MODE=create
ASSUME_YES="${ASSUME_YES:-0}"
ARGS=("$@")

SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
  -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=8)
SSH_KEY_FILE=""

usage() {
  cat <<EOF
Usage: ${SCRIPT_NAME} [options]

Provision an unprivileged Debian LXC container on Proxmox VE for Cloudy.

Profiles:
  --dev             Docker Swarm manager + Traefik edge  (VMID 241, .241)
  --dev-worker      Docker Swarm worker                  (VMID 242, .242)
  --pihole          Pi-hole DNS LXC (no Docker)          (VMID 240, .240)
  --prod-manager    Production Swarm manager + edge      (VMID 250, .250)
  --prod-worker     Production Swarm worker              (VMID 251, .251)

Modes:
  --upgrade         Upgrade the selected profile's Debian 12 (bookworm)
                    container to Debian 13 (trixie) in place: rewrite apt
                    sources to trixie, run apt update, upgrade
                    --without-new-pkgs, full-upgrade, autoremove --purge, and
                    modernize-sources
  --destroy         Stop and remove the container (keeps DATA_PATH)

Options:
  -y, --yes         Skip the confirmation prompts used by --destroy/--upgrade
  -h, --help        Show this help

Environment (all optional; profile defaults are applied when unset):
  PVE_HOST=root@proxmox00      Run Proxmox steps on a remote host
  VMID=241 LXC_NAME=... LXC_IP=...
  IP_PREFIX=192.168.50 CIDR=24 GATEWAY=192.168.50.1
  NAMESERVER=192.168.50.1      DNS server configured in the container (default: gateway)
  SEARCHDOMAIN=               Leave unset: single-label lookups must resolve via Docker DNS, not public wildcard DNS
  CORES=4 MEMORY_MB=12288 SWAP_MB=0 DISK_SIZE=64
  DISK_STORAGE=ceph_pool       Proxmox storage for the rootfs (RBD; local-lvm for SSD)
  BRIDGE=vmbr0 VLAN_TAG=       Network settings
  FEATURES=nesting=1,keyctl=1  LXC features (Docker profiles)
  DATA_PATH=/mnt/pve/cephfs/cloudy-dev
                               CephFS host dir (or volume) mounted at /mnt/data;
                               must be on a mounted CephFS (storage ID from pvesm status)
  MEDIA_PATH=/mnt/pve/media    Host dir or CIFS/NFS mount exported at /var/media
                               (enable external media volumes; unset for dev)
  TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst
                               Existing LXC template (otherwise auto-downloaded)
  TEMPLATE_STORAGE=local TEMPLATE_SERIES=debian-13-standard
  SSH_KEY=~/.ssh/id_rsa.pub SSH_PUBKEY=...
  FORCE=0                      Allow an IP that already answers pings
EOF
}

apply_profile() {
  local profile="$1"
  case "$profile" in
    pihole)
      VMID="${VMID:-240}" LXC_NAME="${LXC_NAME:-pihole}" LXC_IP="${LXC_IP:-${IP_PREFIX}.240}"
      CORES="${CORES:-1}" MEMORY_MB="${MEMORY_MB:-512}" DISK_SIZE="${DISK_SIZE:-4}"
      NAMESERVER="${NAMESERVER:-$GATEWAY}"
      FEATURES="${FEATURES:-}"
      DATA_PATH="${DATA_PATH:-}"
      ;;
    dev)
      VMID="${VMID:-241}" LXC_NAME="${LXC_NAME:-cloudy-dev-01}" LXC_IP="${LXC_IP:-${IP_PREFIX}.241}"
      CORES="${CORES:-4}" MEMORY_MB="${MEMORY_MB:-12288}" DISK_SIZE="${DISK_SIZE:-64}"
      NAMESERVER="${NAMESERVER:-$GATEWAY}"
      FEATURES="${FEATURES:-nesting=1,keyctl=1}"
      DATA_PATH="${DATA_PATH:-/mnt/pve/cephfs/cloudy-dev}"
      ;;
    dev-worker)
      VMID="${VMID:-242}" LXC_NAME="${LXC_NAME:-cloudy-dev-02}" LXC_IP="${LXC_IP:-${IP_PREFIX}.242}"
      CORES="${CORES:-4}" MEMORY_MB="${MEMORY_MB:-8192}" DISK_SIZE="${DISK_SIZE:-64}"
      NAMESERVER="${NAMESERVER:-$GATEWAY}"
      FEATURES="${FEATURES:-nesting=1,keyctl=1}"
      DATA_PATH="${DATA_PATH:-/mnt/pve/cephfs/cloudy-dev}"
      ;;
    prod-manager)
      VMID="${VMID:-250}" LXC_NAME="${LXC_NAME:-cloudy-prod-01}" LXC_IP="${LXC_IP:-${IP_PREFIX}.250}"
      CORES="${CORES:-4}" MEMORY_MB="${MEMORY_MB:-16384}" DISK_SIZE="${DISK_SIZE:-200}"
      NAMESERVER="${NAMESERVER:-$GATEWAY}"
      FEATURES="${FEATURES:-nesting=1,keyctl=1}"
      DATA_PATH="${DATA_PATH:-/mnt/pve/cephfs/cloudy-prod}"
      MEDIA_PATH="${MEDIA_PATH:-/mnt/pve/media}"
      ;;
    prod-worker)
      VMID="${VMID:-251}" LXC_NAME="${LXC_NAME:-cloudy-prod-02}" LXC_IP="${LXC_IP:-${IP_PREFIX}.251}"
      CORES="${CORES:-4}" MEMORY_MB="${MEMORY_MB:-8192}" DISK_SIZE="${DISK_SIZE:-80}"
      NAMESERVER="${NAMESERVER:-$GATEWAY}"
      FEATURES="${FEATURES:-nesting=1,keyctl=1}"
      DATA_PATH="${DATA_PATH:-/mnt/pve/cephfs/cloudy-prod}"
      MEDIA_PATH="${MEDIA_PATH:-/mnt/pve/media}"
      ;;
    *) die "unknown profile: ${profile}" ;;
  esac
}

parse_args() {
  while (($#)); do
    case "$1" in
      --dev) PROFILE=dev ;;
      --dev-worker) PROFILE=dev-worker ;;
      --pihole) PROFILE=pihole ;;
      --prod-manager) PROFILE=prod-manager ;;
      --prod-worker) PROFILE=prod-worker ;;
      --upgrade) MODE=upgrade ;;
      --destroy) MODE=destroy ;;
      -y | --yes) ASSUME_YES=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "unknown option: $1 (see --help)" ;;
    esac
    shift
  done
}

validate_config() {
  [[ "$VMID" =~ ^[0-9]+$ ]] || die "VMID must be a number"
  ((VMID >= 100)) || die "VMID must be >= 100"
  [[ "$LXC_NAME" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "LXC_NAME must be a DNS-safe name"
  [[ "$CIDR" =~ ^[0-9]+$ ]] || die "CIDR must be a number"
  [[ -n "$LXC_IP" ]] || die "LXC_IP is required"
  [[ "$CORES" =~ ^[0-9]+$ ]] || die "CORES must be a number"
  [[ "$MEMORY_MB" =~ ^[0-9]+$ ]] || die "MEMORY_MB must be a number"
  [[ "$DISK_SIZE" =~ ^[0-9]+$ ]] || die "DISK_SIZE must be a number (GiB)"
}

resolve_ssh_pubkey() {
  if [[ -z "$SSH_PUBKEY" ]]; then
    local key="${SSH_KEY/#\~/${HOME}}"
    [[ -f "$key" ]] || die "SSH public key not found: ${key} (set SSH_KEY or SSH_PUBKEY)"
    SSH_PUBKEY="$(head -n1 "$key")"
  fi
  [[ "$SSH_PUBKEY" == ssh-* ]] || die "SSH_PUBKEY does not look like an SSH public key"
}

write_ssh_key_file() {
  SSH_KEY_FILE="$(mktemp "${TMPDIR:-/tmp}/lxc-proxmox-key.XXXXXX")"
  printf '%s\n' "$SSH_PUBKEY" >"$SSH_KEY_FILE"
  # shellcheck disable=SC2064
  trap "rm -f '${SSH_KEY_FILE}'" EXIT
}

remote_mode() {
  [[ -n "$PVE_HOST" && "${PVE_REMOTE:-0}" != "1" ]]
}

forward_env() {
  local -a fwd=()
  local var
  for var in VMID LXC_NAME LXC_IP IP_PREFIX CIDR GATEWAY BRIDGE VLAN_TAG \
    NAMESERVER SEARCHDOMAIN CORES MEMORY_MB SWAP_MB DISK_STORAGE DISK_SIZE \
    FEATURES DATA_PATH MEDIA_PATH TEMPLATE_STORAGE TEMPLATE TEMPLATE_SERIES LXC_TAG \
    SSH_PUBKEY FORCE ASSUME_YES; do
    if [[ -n "${!var:-}" ]]; then
      fwd+=("${var}=${!var}")
    fi
  done
  if ((${#fwd[@]})); then
    printf '%q ' "${fwd[@]}"
  fi
}

confirm_remote_action() {
  if [[ "$ASSUME_YES" == "1" ]]; then
    return 0
  fi
  local answer
  case "$MODE" in
    upgrade)
      read -r -p "Upgrade CT ${VMID} (${LXC_NAME}) from Debian 12 to Debian 13? Services may restart. [y/N] " answer
      ;;
    destroy)
      read -r -p "Destroy CT ${VMID} (${LXC_NAME})? This deletes its rootfs but not ${DATA_PATH:-/mnt/data}. [y/N] " answer
      ;;
    *)
      return 0
      ;;
  esac
  case "$answer" in
    [Yy] | [Yy][Ee][Ss]) ;;
    *) die "aborted" ;;
  esac
  ASSUME_YES=1
}

dispatch_remote() {
  log "Provisioning on ${PVE_HOST}"
  local env_str arg_str
  env_str="$(forward_env)"
  arg_str=""
  if ((${#ARGS[@]})); then
    arg_str="$(printf '%q ' "${ARGS[@]}")"
  fi
  # shellcheck disable=SC2029
  ssh "${SSH_OPTS[@]}" "$PVE_HOST" "PVE_REMOTE=1 ${env_str}bash -s -- ${arg_str}" <"$SCRIPT_PATH"
}

# ---------------------------------------------------------------------------
# Proxmox side
# ---------------------------------------------------------------------------
check_proxmox() {
  command -v pct >/dev/null 2>&1 ||
    die "pct not found - run this on a Proxmox VE host or set PVE_HOST"
  [[ -d /etc/pve ]] || die "/etc/pve not found - this does not look like Proxmox VE"
  if command -v pvesm >/dev/null 2>&1; then
    pvesm status --storage "$DISK_STORAGE" >/dev/null 2>&1 ||
      die "storage '${DISK_STORAGE}' is not available (set DISK_STORAGE, e.g. ceph_pool or local-lvm)"
  fi
}

is_cephfs_path() {
  local path="$1"
  while [[ ! -e "$path" ]]; do
    path="$(dirname -- "$path")"
  done
  grep -Eq '^ceph(fs)?$' <<< "$(findmnt -n -o FSTYPE -T "$path" 2>/dev/null)"
}

pve_storage_mountpoint() {
  local path="$1"
  while [[ ! -e "$path" ]]; do
    path="$(dirname -- "$path")"
  done
  findmnt -n -o TARGET -T "$path" 2>/dev/null
}

ensure_pve_storage_mounted() {
  local path="$1"
  [[ "$path" == /mnt/pve/* ]] || return 0
  [[ "$(pve_storage_mountpoint "$path")" == /mnt/pve/* ]] && return 0
  # PVE mounts managed storages lazily; trigger activation only when the path is not already mounted.
  pvesm status >/dev/null 2>&1 || true
  [[ "$(pve_storage_mountpoint "$path")" == /mnt/pve/* ]]
}

prepare_data_path() {
  [[ -n "$DATA_PATH" ]] || return 0
  case "$DATA_PATH" in
    /mnt/pve/*)
      if ! ensure_pve_storage_mounted "$DATA_PATH" || ! is_cephfs_path "$DATA_PATH"; then
        die "DATA_PATH '${DATA_PATH}' is not on a mounted CephFS (check pvesm status / storage ID; expected /mnt/pve/cephfs/...)"
      fi
      ;;
  esac
  case "$DATA_PATH" in
    /*)
      if [[ ! -d "$DATA_PATH" ]]; then
        mkdir -p -- "$DATA_PATH"
        chown 100000:100000 -- "$DATA_PATH" ||
          warn "${LXC_NAME}: could not chown ${DATA_PATH} to 100000:100000 (needed for the unprivileged CT idmap)"
      fi
      ;;
  esac
}

host_arch() {
  case "$(uname -m)" in
    x86_64 | amd64) echo amd64 ;;
    aarch64 | arm64) echo arm64 ;;
    *) echo amd64 ;;
  esac
}

ensure_template() {
  [[ -n "$TEMPLATE" ]] && return 0

  local arch tpl
  arch="$(host_arch)"
  tpl="$(pveam list "$TEMPLATE_STORAGE" 2>/dev/null | awk '{print $1}' |
    grep -E "${TEMPLATE_SERIES}_.*_${arch}\.tar\.(zst|xz)$" | sort -V | tail -n1 || true)"

  if [[ -z "$tpl" ]]; then
    command -v pveam >/dev/null 2>&1 || die "pveam not found; set TEMPLATE explicitly"
    log "No ${TEMPLATE_SERIES} (${arch}) template found; updating template list"
    pveam update >/dev/null
    local remote_name
    remote_name="$(pveam available --section system | awk '{print $2}' |
      grep -E "${TEMPLATE_SERIES}_.*_${arch}\.tar\.(zst|xz)$" | sort -V | tail -n1 || true)"
    [[ -n "$remote_name" ]] || die "no ${TEMPLATE_SERIES} template available for ${arch}; set TEMPLATE"
    log "Downloading ${remote_name} into ${TEMPLATE_STORAGE}"
    pveam download "$TEMPLATE_STORAGE" "$remote_name" >/dev/null
    tpl="${TEMPLATE_STORAGE}:vztmpl/${remote_name}"
  fi

  TEMPLATE="$tpl"
  log "Using LXC template ${TEMPLATE}"
}

ct_exists() {
  pct config "$VMID" >/dev/null 2>&1
}

start_ct() {
  if [ "$(pct status "$VMID" 2>/dev/null)" != "status: running" ]; then
    log "${LXC_NAME}: starting CT ${VMID}"
    pct start "$VMID" >/dev/null
    local i
    for ((i = 0; i < 30; i++)); do
      [ "$(pct status "$VMID" 2>/dev/null)" = "status: running" ] && return 0
      sleep 1
    done
    die "${LXC_NAME}: CT ${VMID} did not start"
  fi
}

install_ssh_key() {
  [[ -n "$SSH_KEY_FILE" && -f "$SSH_KEY_FILE" ]] || return 0
  pct exec "$VMID" -- sh -c \
    'mkdir -p /root/.ssh && chmod 700 /root/.ssh && cat > /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys' \
    <"$SSH_KEY_FILE"
  log "${LXC_NAME}: installed root SSH key"
}

prepare_media_path() {
  [[ -n "$MEDIA_PATH" ]] || return 0
  if [[ "$MEDIA_PATH" == /mnt/pve/* ]]; then
    ensure_pve_storage_mounted "$MEDIA_PATH" ||
      die "MEDIA_PATH '${MEDIA_PATH}' is not a mounted PVE storage (check 'pvesm status')"
  fi
  [[ -d "$MEDIA_PATH" ]] || die "MEDIA_PATH '${MEDIA_PATH}' does not exist on this Proxmox host"
  ls -- "$MEDIA_PATH" >/dev/null 2>&1 ||
    die "MEDIA_PATH '${MEDIA_PATH}' is not readable/mounted (pass MEDIA_PATH= to skip)"
}

create_ct() {
  check_proxmox
  prepare_data_path
  prepare_media_path
  write_ssh_key_file
  ensure_template

  if ct_exists; then
    log "${LXC_NAME}: CT ${VMID} already exists - leaving it untouched"
    start_ct
    install_ssh_key
    print_next_steps
    return 0
  fi

  if qm status "$VMID" >/dev/null 2>&1; then
    die "VMID ${VMID} is already used by a VM on this Proxmox host"
  fi
  if ping -c1 -W1 "$LXC_IP" >/dev/null 2>&1 && [[ "$FORCE" != "1" ]]; then
    die "IP ${LXC_IP} is already answering; change LXC_IP or set FORCE=1"
  fi

  log "${LXC_NAME}: creating CT ${VMID} (${LXC_IP}/${CIDR}, ${CORES} vCPU, ${MEMORY_MB} MiB, ${DISK_SIZE} GiB)"
  local -a args=(
    --hostname "$LXC_NAME"
    --description "managed by ${SCRIPT_NAME}: ${LXC_NAME} (${LXC_IP})"
    --ostype debian
    --arch "$(host_arch)"
    --unprivileged 1
    --cores "$CORES"
    --memory "$MEMORY_MB"
    --swap "$SWAP_MB"
    --rootfs "${DISK_STORAGE}:${DISK_SIZE}"
    --net0 "name=eth0,bridge=${BRIDGE}${VLAN_TAG:+,tag=${VLAN_TAG}},ip=${LXC_IP}/${CIDR},gw=${GATEWAY},type=veth"
    --nameserver "$NAMESERVER"
    --onboot 1
  )
  if [[ -n "$SEARCHDOMAIN" ]]; then
    args+=(--searchdomain "$SEARCHDOMAIN")
  fi
  if [[ -n "$FEATURES" ]]; then
    args+=(--features "$FEATURES")
  fi
  local mp_index=0
  if [[ -n "$DATA_PATH" ]]; then
    local data_mp="${DATA_PATH},mp=/mnt/data,backup=0,mountoptions=noatime"
    # CephFS host paths are mounted cluster-wide; mark them shared so the CT can migrate.
    if [[ "$DATA_PATH" == /mnt/pve/* ]]; then
      data_mp+=",shared=1"
    fi
    args+=("--mp${mp_index}" "$data_mp")
    mp_index=$((mp_index + 1))
  fi
  if [[ -n "$MEDIA_PATH" ]]; then
    args+=("--mp${mp_index}" "${MEDIA_PATH},mp=/var/media,shared=1,mountoptions=noatime")
  fi

  pct create "$VMID" "$TEMPLATE" "${args[@]}" >/dev/null
  pct set "$VMID" --tags "$LXC_TAG" >/dev/null 2>&1 ||
    warn "${LXC_NAME}: could not set tag '${LXC_TAG}' (ignored)"
  start_ct
  install_ssh_key
  print_next_steps
}

upgrade_ct() {
  check_proxmox
  ct_exists || die "CT ${VMID} (${LXC_NAME}) does not exist - create it first"
  if [[ "$ASSUME_YES" != "1" ]]; then
    local answer
    read -r -p "Upgrade CT ${VMID} (${LXC_NAME}) from Debian 12 to Debian 13? Services may restart. [y/N] " answer
    case "$answer" in
      [Yy] | [Yy][Ee][Ss]) ;;
      *) die "aborted" ;;
    esac
  fi

  local was_running=0
  if [ "$(pct status "$VMID" 2>/dev/null)" = "status: running" ]; then
    was_running=1
  else
    log "${LXC_NAME}: starting stopped CT ${VMID} for upgrade"
    start_ct
  fi

  local version_id codename os_release
  os_release="$(pct exec "$VMID" -- sh -c '. /etc/os-release && printf "%s %s" "${VERSION_ID:-unknown}" "${VERSION_CODENAME:-unknown}"' 2>/dev/null || true)"
  read -r version_id codename <<<"${os_release:-unknown unknown}" || true
  version_id="${version_id:-unknown}"
  codename="${codename:-unknown}"
  log "${LXC_NAME}: current Debian ${version_id} (${codename})"

  case "$codename" in
    trixie)
      log "${LXC_NAME}: already Debian 13 (trixie); refreshing packages"
      ;;
    bookworm)
      log "${LXC_NAME}: switching apt sources from bookworm to trixie"
      pct exec "$VMID" -- sh -c '
        set -eu
        for file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
          [ -f "$file" ] || continue
          sed -i "s/bookworm/trixie/g" "$file"
        done
      ' </dev/null
      ;;
    *)
      die "${LXC_NAME}: unsupported Debian release '${codename}' (expected bookworm or trixie)"
      ;;
  esac

  log "${LXC_NAME}: running apt update, upgrade --without-new-pkgs, full-upgrade, autoremove, and modernize-sources"
  pct exec "$VMID" -- env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a \
    APT_LISTCHANGES_FRONTEND=none UCF_FORCE_CONFFOLD=1 apt update </dev/null
  pct exec "$VMID" -- env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a \
    APT_LISTCHANGES_FRONTEND=none UCF_FORCE_CONFFOLD=1 apt -y \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold \
    upgrade --without-new-pkgs </dev/null
  pct exec "$VMID" -- env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a \
    APT_LISTCHANGES_FRONTEND=none UCF_FORCE_CONFFOLD=1 apt -y \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold \
    full-upgrade </dev/null
  pct exec "$VMID" -- env DEBIAN_FRONTEND=noninteractive apt -y autoremove --purge </dev/null
  pct exec "$VMID" -- env DEBIAN_FRONTEND=noninteractive apt modernize-sources --yes </dev/null

  local new_version
  new_version="$(pct exec "$VMID" -- cat /etc/debian_version 2>/dev/null </dev/null | tr -d '\r\n' || true)"
  [[ "$new_version" == 13.* ]] || die "${LXC_NAME}: upgrade did not reach Debian 13 (found '${new_version}')"
  log "${LXC_NAME}: now Debian ${new_version}"

  if [[ "$was_running" != "1" ]]; then
    log "${LXC_NAME}: stopping CT ${VMID} again (was stopped before upgrade)"
    pct stop "$VMID" --timeout 30 >/dev/null 2>&1 || true
  else
    warn "${LXC_NAME}: restart services or reboot the CT to finish the Debian 13 upgrade"
  fi
}

destroy_ct() {
  check_proxmox
  if ! ct_exists; then
    log "CT ${VMID} does not exist - nothing to destroy"
    return 0
  fi
  if [[ "$ASSUME_YES" != "1" ]]; then
    local answer
    read -r -p "Destroy CT ${VMID} (${LXC_NAME})? This deletes its rootfs but not ${DATA_PATH:-/mnt/data}. [y/N] " answer
    case "$answer" in
      [Yy] | [Yy][Ee][Ss]) ;;
      *) die "aborted" ;;
    esac
  fi
  if [ "$(pct status "$VMID" 2>/dev/null)" = "status: running" ]; then
    pct stop "$VMID" --timeout 30 >/dev/null 2>&1 || true
  fi
  pct destroy "$VMID" --purge >/dev/null
  log "Destroyed CT ${VMID} (${LXC_NAME}); ${DATA_PATH:-/mnt/data} was left untouched"
}

print_next_steps() {
  local profile_inventory="dev"
  case "$PROFILE" in
    prod-*) profile_inventory="prod" ;;
  esac
  log "${LXC_NAME}: ready at ${LXC_IP}"
  printf '    ssh root@%s\n' "$LXC_IP"
  if [[ "$PROFILE" == pihole ]]; then
    printf '    ansible-playbook -i ansible/inventory/%s.yml ansible/Playbooks/pihole.yml\n' "$profile_inventory"
  else
    printf '    ansible-playbook -i ansible/inventory/%s.yml ansible/Playbooks/proxmox-lxc.yml\n' "$profile_inventory"
  fi
}

main() {
  parse_args "${ARGS[@]}"
  apply_profile "$PROFILE"
  validate_config

  if remote_mode; then
    if [[ "$MODE" == create ]]; then
      resolve_ssh_pubkey
    fi
    confirm_remote_action
    dispatch_remote
    return 0
  fi

  if [[ "$MODE" == destroy ]]; then
    destroy_ct
    return 0
  fi

  if [[ "$MODE" == upgrade ]]; then
    upgrade_ct
    return 0
  fi

  resolve_ssh_pubkey
  create_ct
}

main
