#!/usr/bin/env bash
# =============================================================================
#  📄🔊 OpenReader-Proxmox – Mock-Harness
#  Testet install/openreader.sh gegen eine gemockte Proxmox- und
#  Container-Umgebung (unshare -r, Fake-Binaries für Host + CT).
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/openreader.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }

MK=$(mktemp -d /tmp/openreader-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
  if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi
}
trap cleanup EXIT

HS="$MK/state"
HOSTBIN="$MK/bin-host"
MOCKS="$MK/mocks-inner"
CASES="$MK/cases"
CT_IP="10.120.5.42"
VERBOSE="${HARNESS_VERBOSE:-0}"
mkdir -p "$HS/templates" "$HOSTBIN" "$MOCKS" "$CASES" "$MK/etc" "$MK/opt" \
         "$MK/var/log" "$MK/root" "$MK/tmp" "$MK/usr/bin" "$MK/usr/local/bin" \
         "$MK/etc/systemd/system"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""; CASE_N=0
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }
t()    { CASE_N=$((CASE_N + 1)); CUR_NAME="$1"; CUR_DIR="$CASES/case.$(printf %02d "$CASE_N")"; mkdir -p "$CUR_DIR"; }

assert_exit() {
  local want="$1" got="$2"
  if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"
  else fail "exit=$got, erwartet $want"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_nonzero() {
  local got="$1"
  if [[ "$got" != "0" ]]; then pass "exit=$got (≠0, erwartet)"
  else fail "exit=0, Fehler erwartet"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_out() {
  if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
  else fail "Ausgabe enthält NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_no_out() {
  if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
  else pass "Ausgabe enthält nicht: $1"; fi
}
assert_out_re() {
  if /bin/grep -qE -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe matcht: $1"
  else fail "Ausgabe matcht NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_file() {
  if [[ -f "$1" ]]; then pass "Datei: ${1#"$MK"}"
  else fail "Datei fehlt: ${1#"$MK"}"; fi
}
assert_dir() {
  if [[ -d "$1" ]]; then pass "Verzeichnis: ${1#"$MK"}"
  else fail "Verzeichnis fehlt: ${1#"$MK"}"; fi
}
assert_no_file() {
  if [[ ! -e "$1" ]]; then pass "Datei fehlt (korrekt): ${1#"$MK"}"
  else fail "Datei existiert (sollte nicht): ${1#"$MK"}"; fi
}
assert_fcontains() {
  if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"
  else fail "$(basename "$1") enthält NICHT: $2"; fi
}
assert_no_fcontains() {
  if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "$(basename "$1") enthält (sollte nicht): $2"
  else pass "$(basename "$1") enthält nicht (korrekt): $2"; fi
}
assert_fregex() {
  if [[ -f "$1" ]] && /bin/grep -qE -- "$2" "$1"; then pass "$(basename "$1") matcht: $2"
  else fail "$(basename "$1") matcht NICHT: $2"; fi
}
assert_calls() {
  local want="$1" needle="$2" got
  got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
  if [[ "${got:-0}" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"
  else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_no_calls() {
  local needle="$1" got
  got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
  if [[ "${got:-0}" -eq 0 ]]; then pass "Calls 0: $needle"
  else fail "Calls >0 (unerwartet): $needle (ist $got)"; fi
}
dump_case() {
  echo "---- out.log ($CUR_NAME) ----"; tail -n 100 "$CUR_DIR/out.log" 2>/dev/null
  echo "---- calls.log ----"; tail -n 60 "$HS/calls.log" 2>/dev/null
}

# ── Host-Mocks ──────────────────────────────────────────────────────────────
cat > "$HOSTBIN/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$HOSTBIN/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ "${1:-}" == "get" && "${2:-}" == "/cluster/nextid" ]]; then
  printf '"%s"\n' "$(cat "$HS/nextid" 2>/dev/null || echo 150)"
  exit 0
fi
exit 0
EOF

cat > "$HOSTBIN/mock-qm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
case "${1:-}" in
  list) printf '      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n'; cat "$HS/qm_list" 2>/dev/null; exit 0 ;;
  status) if /bin/grep -qE "^[[:space:]]*${2:-}[[:space:]]" "$HS/qm_list" 2>/dev/null; then exit 0; else exit 2; fi ;;
  *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
cat "$HS/pvesm_rows"
EOF

cat > "$HOSTBIN/mock-pveam" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
case "${1:-}" in
  update) exit 0 ;;
  available) cat "$HS/pveam_available"; exit 0 ;;
  list)
    for f in "$HS/templates"/*; do
      [[ -e "$f" ]] || continue
      printf 'local:vztmpl/%s  123.93MB\n' "$(basename "$f")"
    done
    exit 0 ;;
  download)
    [[ -f "$HS/download_fail" ]] && exit 1
    touch "$HS/templates/$(basename "${*: -1}")"
    exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
if [[ "${1:-}" == "--print-architecture" ]]; then
  cat "$HARNESS_STATE/arch" 2>/dev/null || echo amd64
fi
exit 0
EOF

cat > "$HOSTBIN/mock-pct" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"; id="${2:-}"
shift || true; shift || true

case "$cmd" in
  list)
    printf 'VMID       Status     Lock Name\n'
    cat "$HS/ct_list" 2>/dev/null
    exit 0 ;;
  status)
    f="$HS/ct_${id}.status"
    [[ -f "$f" ]] || exit 2
    echo "status: $(cat "$f")"; exit 0 ;;
  config)
    [[ -f "$HS/ct_${id}.status" ]] || exit 2
    echo "hostname: $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
    echo "cores: $(cat "$HS/ct_${id}.cores" 2>/dev/null || echo 4)"
    echo "memory: $(cat "$HS/ct_${id}.memory" 2>/dev/null || echo 4096)"
    echo "swap: $(cat "$HS/ct_${id}.swap" 2>/dev/null || echo 2048)"
    echo "onboot: $(cat "$HS/ct_${id}.onboot" 2>/dev/null || echo 0)"
    echo "unprivileged: $(cat "$HS/ct_${id}.unpriv" 2>/dev/null || echo 1)"
    echo "features: $(cat "$HS/ct_${id}.features" 2>/dev/null || echo nesting=1,keyctl=1)"
    echo "rootfs: $(cat "$HS/ct_${id}.rootfs" 2>/dev/null || echo local-lvm:vm-$id-disk-0,size=12G)"
    echo "description: $(cat "$HS/ct_${id}.description" 2>/dev/null || echo openreader)"
    exit 0 ;;
  set)
    prev=""
    for a in "$@"; do
      case "$a" in
        --onboot) prev="onboot" ;;
        --memory) prev="memory" ;;
        --cores) prev="cores" ;;
        *)
          case "$prev" in
            onboot) echo "$a" > "$HS/ct_${id}.onboot" ;;
            memory) echo "$a" > "$HS/ct_${id}.memory" ;;
            cores) echo "$a" > "$HS/ct_${id}.cores" ;;
          esac
          prev=""
          ;;
      esac
    done
    exit 0 ;;
  create)
    if [[ -f "$HS/create_fail" ]]; then echo "mock: pct create fehlgeschlagen" >&2; exit 255; fi
    tmpl="$1"; shift
    tmpl_base="${tmpl##*/}"
    if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
      echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
    fi
    hostname="ct-$id"; rootfs="local-lvm:vm-$id-disk-0,size=12G"; cores=4; memory=4096
    swap=2048; net0=""; unpriv=1; features=""; desc=""; startflag=0
    prev=""
    for a in "$@"; do
      case "$prev" in
        --hostname) hostname="$a" ;;
        --cores) cores="$a" ;;
        --memory) memory="$a" ;;
        --swap) swap="$a" ;;
        --rootfs) st="${a%%:*}"; sz="${a##*:}"; rootfs="${st}:vm-${id}-disk-0,size=${sz}G" ;;
        --net0) net0="$a" ;;
        --unprivileged) unpriv="$a" ;;
        --features) features="$a" ;;
        --description) desc="$a" ;;
        --start) startflag="$a" ;;
      esac
      prev="$a"
    done
    { echo "TEMPLATE=$tmpl"; printf 'ARGS=%s\n' "$*"; } > "$HS/ct_${id}.create"
    echo "$hostname" > "$HS/ct_${id}.hostname"
    echo "$cores" > "$HS/ct_${id}.cores"
    echo "$memory" > "$HS/ct_${id}.memory"
    echo "$swap" > "$HS/ct_${id}.swap"
    echo "$rootfs" > "$HS/ct_${id}.rootfs"
    echo "$net0" > "$HS/ct_${id}.net0"
    echo "$unpriv" > "$HS/ct_${id}.unpriv"
    echo "$features" > "$HS/ct_${id}.features"
    echo "$desc" > "$HS/ct_${id}.description"
    echo "0" > "$HS/ct_${id}.onboot"
    if [[ "$startflag" == "1" ]]; then
      echo "running" > "$HS/ct_${id}.status"
      echo "$id running $hostname" >> "$HS/ct_list"
    else
      echo "stopped" > "$HS/ct_${id}.status"
      echo "$id stopped $hostname" >> "$HS/ct_list"
    fi
    if [[ "$net0" =~ ip=([0-9.]+)/([0-9]+) ]]; then
      echo "${BASH_REMATCH[1]}" > "$HS/ct_ip"
    fi
    c=$(cat "$HS/create_count" 2>/dev/null || echo 0); echo $((c + 1)) > "$HS/create_count"
    exit 0 ;;
  start)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    echo "running" > "$HS/ct_${id}.status"
    /bin/sed -i "s|^$id .*|$id running $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
    exit 0 ;;
  stop)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    echo "stopped" > "$HS/ct_${id}.status"
    /bin/sed -i "s|^$id .*|$id stopped $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
    exit 0 ;;
  destroy)
    /bin/sed -i "/^$id /d" "$HS/ct_list"
    rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname \
          "$HS/ct_${id}".onboot "$HS/ct_${id}".cores "$HS/ct_${id}".memory \
          "$HS/ct_${id}".swap "$HS/ct_${id}".rootfs "$HS/ct_${id}".net0 \
          "$HS/ct_${id}".unpriv "$HS/ct_${id}".features "$HS/ct_${id}".description
    exit 0 ;;
  exec)
    [[ "${1:-}" == "--" ]] && shift
    if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
      echo "mock: CT $id läuft nicht" >&2
      echo "pct exec $id (ABGELEHNT – CT gestoppt)" >> "$HS/calls.log"
      exit 255
    fi
    if [[ -f "$HS/exec_fail" ]]; then echo "mock: exec erzwingt Fehler" >&2; exit 255; fi
    rewrite_path() {
      local a="$1"
      case "$a" in "$MK"/*|"$MK") printf '%s' "$a"; return ;; esac
      a="${a//\/tmp\//$MK/tmp/}"
      a="${a//\/opt\/openreader/$MK/opt/openreader}"
      a="${a//\/etc\//$MK/etc/}"
      a="${a//\/var\/log\//$MK/var/log/}"
      a="${a//\/root\//$MK/root/}"
      a="${a//\/usr\/local\//$MK/usr/local/}"
      a="${a//\/usr\/bin\//$MK/usr/bin/}"
      printf '%s' "$a"
    }
    newargs=()
    for a in "$@"; do newargs+=("$(rewrite_path "$a")"); done
    exec env -i PATH="$MK/mocks-inner:$MK/usr/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        HARNESS_STATE="$HS" MKROOT="$MK" HOME=/root TERM=dumb LANG=C.UTF-8 "${newargs[@]}"
    ;;
  *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
orig="$*"
url=""; outfile=""; writefmt=""; data=""; have_data=0
while (( $# > 0 )); do
  case "$1" in
    -o|--output) outfile="${2:-}"; shift 2 ;;
    -w|--write-out) writefmt="${2:-}"; shift 2 ;;
    --max-time|-m|--connect-timeout|--retry|--retry-delay|-H|--header|-X|--request)
      shift 2 ;;
    --data-binary|--data|--data-raw|-d) data="${2:-}"; have_data=1; shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
if [[ "$have_data" == "1" && "$data" == "@-" ]]; then
  data=$(cat)
fi
echo "curl $orig" >> "$HS/calls.log" 2>/dev/null || true
emit_body() {
  if [[ -n "$outfile" ]]; then
    [[ "$outfile" != "/dev/null" ]] && printf '%s' "$1" > "$outfile"
  else
    printf '%s' "$1"
  fi
}
emit_code() { if [[ "$writefmt" == *http_code* ]]; then printf '%s' "$1"; fi; }

case "$url" in
  https://api.github.com/repos/richardr1126/openreader/releases/latest)
    if [[ -f "$HS/release_fail" ]]; then emit_code 000; exit 22; fi
    tag=$(cat "$HS/latest_tag" 2>/dev/null || echo v5.8.1)
    emit_body "{\"tag_name\":\"${tag}\"}"
    emit_code 200
    exit 0 ;;
esac
if [[ "$url" =~ ^http://[0-9.]+:[0-9]+/$ ]]; then
  if [[ -f "$HS/http_fail" || ! -f "$HS/stack_running" ]]; then emit_code 000; exit 7; fi
  emit_body '<html><title>OpenReader</title></html>'; emit_code 200; exit 0
fi
if [[ "$url" =~ ^http://[0-9.]+:[0-9]+/manifest\.json$ ]]; then
  if [[ -f "$HS/http_fail" || ! -f "$HS/stack_running" ]]; then emit_code 000; exit 7; fi
  emit_body '{"name":"OpenReader","short_name":"OpenReader","display":"standalone"}'; emit_code 200; exit 0
fi
if [[ "$url" =~ ^http://[0-9.]+:[0-9]+/health/live$ ]]; then
  if [[ -f "$HS/worker_fail" || -f "$HS/http_fail" || ! -f "$HS/stack_running" ]]; then emit_code 000; exit 7; fi
  emit_body '{"ok":true}'; emit_code 200; exit 0
fi
if [[ "$url" =~ ^http://[0-9.]+:[0-9]+/api/auth/sign-in/email$ ]]; then
  if [[ ! -f "$HS/stack_running" ]]; then emit_code 000; exit 7; fi
  if [[ -f "$HS/login_fail" ]]; then emit_code 401; exit 0; fi
  case "$data" in
    *'"email"'*'"password"'*) ;;
    *) emit_code 400; exit 0 ;;
  esac
  emit_body '{"user":{"email":"admin@openreader.local"}}'; emit_code 200; exit 0
fi
echo "curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF

# ── Inner-Container-Mocks ───────────────────────────────────────────────────
cat > "$MOCKS/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$MOCKS/apt-get" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "apt-get $*" >> "$HS/calls.log"
sub=""
while (( $# > 0 )); do
  case "$1" in
    -o) shift 2 ;;
    -*) shift ;;
    *) sub="$1"; shift; break ;;
  esac
done
case "$sub" in
  update)
    [[ -f "$HS/apt_fail" ]] && exit 100
    exit 0 ;;
  install)
    for a in "$@"; do
      case "$a" in
        docker-ce|docker-ce-cli|containerd.io|docker-buildx-plugin|docker-compose-plugin)
          echo "$a" >> "$HS/installed_pkgs"
          ln -sf "$MK/mock-docker" "$MK/mocks-inner/docker"
          ln -sf "$MK/mock-docker" "$MK/usr/bin/docker"
          ;;
      esac
    done
    exit 0 ;;
  check) exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$MOCKS/dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "--print-architecture" ]]; then
  echo amd64
  exit 0
fi
if [[ "${1:-}" == "-s" ]]; then
  /bin/grep -qx -- "${2:-}" "$HS/installed_pkgs" 2>/dev/null && exit 0
  exit 1
fi
exit 0
EOF

cat > "$MOCKS/curl" <<'EOF'
#!/usr/bin/env bash
set -u
outfile=""; url=""
while (( $# > 0 )); do
  case "$1" in
    -o|--output) outfile="${2:-}"; shift 2 ;;
    --retry|--retry-delay|--max-time|-m|-H|--header) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
case "$url" in
  https://download.docker.com/linux/debian/gpg)
    body="-----BEGIN PGP PUBLIC KEY BLOCK-----
MOCK
-----END PGP PUBLIC KEY BLOCK-----"
    if [[ -n "$outfile" ]]; then printf '%s\n' "$body" > "$outfile"; else printf '%s\n' "$body"; fi
    exit 0 ;;
esac
echo "inner-curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF

cat > "$MOCKS/timedatectl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$MOCKS/df" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
avail=$(cat "$HS/ct_avail_kb" 2>/dev/null || echo 8000000)
echo "Filesystem     1K-blocks    Used Available Use% Mounted on"
echo "/dev/loop9      20971520 4000000   ${avail}  20% /"
EOF

cat > "$MOCKS/journalctl" <<'EOF'
#!/usr/bin/env bash
echo "-- mock journalctl --"
exit 0
EOF

cat > "$MOCKS/ip" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
ipaddr=$(cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42)
if [[ "${1:-}" == "-4" ]]; then
  echo "2: eth0    inet ${ipaddr}/24 brd 10.120.5.255 scope global eth0"
  exit 0
fi
echo "1: lo: <LOOPBACK,UP> inet 127.0.0.1/8"
echo "2: eth0: <BROADCAST,MULTICAST,UP> inet ${ipaddr}/24"
EOF

cat > "$MOCKS/hostname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-I" ]]; then cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42; else echo openreader; fi
exit 0
EOF

cat > "$MOCKS/systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "systemctl $*" >> "$HS/calls.log"
sub="${1:-}"; shift || true
quiet=0; svc=""
for a in "$@"; do
  case "$a" in
    --quiet|-q|--now|--no-pager|-l) [[ "$a" == "--quiet" || "$a" == "-q" ]] && quiet=1 ;;
    -*) ;;
    *) [[ -z "$svc" ]] && svc="$a" ;;
  esac
done
svc="${svc%.service}"
start_unit() {
  [[ -n "$svc" ]] || return 0
  if [[ "$svc" == "openreader" ]]; then
    if [[ -f "$HS/systemctl_fail" ]]; then echo "mock: systemctl start openreader fehlgeschlagen" >&2; return 1; fi
    touch "$HS/stack_running"
  fi
  touch "$HS/svc_${svc}.active"
}
stop_unit() {
  [[ -n "$svc" ]] || return 0
  rm -f "$HS/svc_${svc}.active"
  if [[ "$svc" == "openreader" ]]; then rm -f "$HS/stack_running"; fi
}
case "$sub" in
  daemon-reload) exit 0 ;;
  enable) echo "$svc" >> "$HS/enabled_units"; exit 0 ;;
  start) start_unit; exit $? ;;
  stop) stop_unit; exit 0 ;;
  restart) stop_unit; start_unit; echo "restart $svc" >> "$HS/restarts.log"; exit $? ;;
  is-active)
    if [[ -f "$HS/svc_${svc}.active" ]]; then (( quiet )) || echo "active"; exit 0; fi
    (( quiet )) || echo "inactive"; exit 3 ;;
  is-enabled) exit 0 ;;
  status) echo "mock: ${svc:-unknown} active (mock)"; exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$MK/mock-docker" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "docker $*" >> "$HS/calls.log"
sub="${1:-}"
case "$sub" in
  --version|-v) echo "Docker version 28.5.1, build mock"; exit 0 ;;
  info) exit 0 ;;
  compose)
    shift
    cwd="$PWD"
    while (( $# > 0 )); do
      case "$1" in
        -f|--file|--env-file|--project-name|-p) shift 2 ;;
        --project-directory) cwd="${2:-$PWD}"; shift 2 ;;
        -*) shift ;;
        *) break ;;
      esac
    done
    csub="${1:-}"; shift || true
    case "$csub" in
      version) echo "Docker Compose version v2.40.3"; exit 0 ;;
      config)
        [[ -f "$HS/compose_config_fail" ]] && { echo "mock: compose config fehlgeschlagen" >&2; exit 15; }
        [[ -f "$cwd/docker-compose.yml" ]] || { echo "docker-compose.yml fehlt" >&2; exit 15; }
        [[ -f "$cwd/.env" ]] || { echo ".env fehlt" >&2; exit 15; }
        /bin/grep -q 'ghcr.io/richardr1126/openreader:' "$cwd/docker-compose.yml" || exit 15
        /bin/grep -q 'ghcr.io/remsky/kokoro-fastapi-cpu:' "$cwd/docker-compose.yml" || exit 15
        exit 0 ;;
      pull)
        if [[ -f "$HS/pull_fail" ]]; then
          if [[ "$(cat "$HS/pull_fail")" == "once" ]]; then rm -f "$HS/pull_fail"; fi
          echo "mock: docker compose pull fehlgeschlagen" >&2
          exit 1
        fi
        /bin/grep -E '^[[:space:]]*image:' "$cwd/docker-compose.yml" > "$HS/images_pulled"
        echo "pulled $(cat "$HS/images_pulled" | tr '\n' ' ')"
        exit 0 ;;
      up)
        [[ -f "$HS/up_fail" ]] && { echo "mock: compose up fehlgeschlagen" >&2; exit 1; }
        touch "$HS/stack_running"
        echo "up $cwd" >> "$HS/stack_up.log"
        exit 0 ;;
      down) rm -f "$HS/stack_running"; exit 0 ;;
      ps)
        if [[ "$*" == *"--services"* ]]; then
          if [[ -f "$HS/stack_running" ]]; then printf 'openreader\nkokoro-tts\n'; fi
        else
          echo "NAME                STATUS"
          if [[ -f "$HS/stack_running" ]]; then
            echo "openreader          running"
            echo "openreader-kokoro   running"
          fi
        fi
        exit 0 ;;
      logs) echo "mock compose logs (openreader/kokoro-tts)"; exit 0 ;;
      *) exit 0 ;;
    esac ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$HOSTBIN"/mock-* "$MOCKS"/* "$MK/mock-docker"
ln -sf "$HOSTBIN/mock-curl"  "$HOSTBIN/curl"
ln -sf "$HOSTBIN/mock-pct"   "$HOSTBIN/pct"
ln -sf "$HOSTBIN/mock-qm"    "$HOSTBIN/qm"
ln -sf "$HOSTBIN/mock-pvesh" "$HOSTBIN/pvesh"
ln -sf "$HOSTBIN/mock-pveam" "$HOSTBIN/pveam"
ln -sf "$HOSTBIN/mock-pvesm" "$HOSTBIN/pvesm"
ln -sf "$HOSTBIN/mock-dpkg"  "$HOSTBIN/dpkg"
ln -sf "$HOSTBIN/mock-sleep" "$HOSTBIN/sleep"

# ── State-Reset ─────────────────────────────────────────────────────────────
reset_state() {
  rm -rf "$HS" "${MK:?}/opt" "${MK:?}/etc/systemd/system" "${MK:?}/var/log" "${MK:?}/root" \
         "${MK:?}/tmp" "${MK:?}/usr/bin" "${MK:?}/usr/local"
  mkdir -p "$HS/templates" "$MK/opt" "$MK/etc/systemd/system" "$MK/var/log" \
           "$MK/root" "$MK/tmp" "$MK/usr/bin" "$MK/usr/local/bin"
  rm -f "$MOCKS/docker"
  echo "$CT_IP" > "$HS/ct_ip"
  echo "150" > "$HS/nextid"
  echo "v5.8.1" > "$HS/latest_tag"
  echo "amd64" > "$HS/arch"
  : > "$HS/ct_list"
  : > "$HS/qm_list"
  : > "$HS/calls.log"
  : > "$HS/installed_pkgs"
  echo "8000000" > "$HS/ct_avail_kb"
  touch "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
  touch "$HS/templates/debian-12-standard_12.12-1_amd64.tar.zst"
  cat > "$MK/etc/os-release" <<'OSR'
ID=debian
VERSION_CODENAME=trixie
OSR
  cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        47526168        23600000   66.80%
local-lvm     lvmthin     active       165195776        20000000       145195776   12.11%
ROWS
  cat > "$HS/pveam_available" <<'AVAIL'
system          debian-13-standard_13.6-1_amd64.tar.zst
system          debian-13-standard_13.6-1_arm64.tar.zst
system          debian-12-standard_12.12-1_amd64.tar.zst
AVAIL
}

run_installer() {
  ( unshare -r env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      OPENREADER_LOG_FILE="$CUR_DIR/installer.log" \
      bash "$SCRIPT" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
  local ec=$?
  /bin/sleep 0.15   # tee-Prozess des Installers auslaufen lassen (Log-Race)
  echo "$ec"
}
run_installer_env() {
  local envs="$1"; shift
  local -a ev=()
  read -r -a ev <<< "$envs"
  ( unshare -r env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      OPENREADER_LOG_FILE="$CUR_DIR/installer.log" "${ev[@]}" \
      bash "$SCRIPT" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
  local ec=$?
  /bin/sleep 0.15
  echo "$ec"
}
run_installer_bash_c() {
  ( unshare -r env -i PATH="$HOSTBIN:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      HARNESS_STATE="$HS" HOME=/root TERM=dumb LANG=C.UTF-8 \
      OPENREADER_LOG_FILE="$CUR_DIR/installer.log" \
      bash -c "$(cat "$SCRIPT")" "$@" < /dev/null > "$CUR_DIR/out.log" 2>&1 )
  local ec=$?
  /bin/sleep 0.15
  echo "$ec"
}

ENV_MOCK="$MK/opt/openreader/.env"
COMPOSE_MOCK="$MK/opt/openreader/docker-compose.yml"
UNIT_MOCK="$MK/etc/systemd/system/openreader.service"

exec > >(tee "$MK/harness.log") 2>&1
echo "════════════════════════════════════════════════════════════"
echo " 📄🔊 OpenReader-Proxmox Harness – $(date +%H:%M:%S)"
echo "════════════════════════════════════════════════════════════"

# ════════════════ 0. Inner-Scripts statisch prüfen ════════════════
t "Inner-Scripts: bash -n"
reset_state
INNER_DIR="$CUR_DIR/inner"
mkdir -p "$INNER_DIR"
awk -v dir="$INNER_DIR" '
  /<<.SCRIPT.$/ { n++; f = dir "/inner-" n ".sh"; next }
  /^SCRIPT$/ { f = ""; next }
  f != "" { print > f }
' "$SCRIPT"
n_inner=$(/bin/ls "$INNER_DIR"/inner-*.sh 2>/dev/null | wc -l)
if [[ "$n_inner" -ge 3 ]]; then pass "3 Inner-Script-Blöcke extrahiert (ist $n_inner)"; else fail "Inner-Script-Blöcke fehlen (ist $n_inner)"; fi
for f in "$INNER_DIR"/inner-*.sh; do
  [[ -e "$f" ]] || continue
  if bash -n "$f" 2>"$CUR_DIR/syntax.err"; then pass "bash -n $(basename "$f")"; else fail "bash -n $(basename "$f")" "$(cat "$CUR_DIR/syntax.err")"; fi
done

# ════════════════ A. Argumente & Validierung ════════════════
t "--help"
reset_state
ec=$(run_installer --help); assert_exit 0 "$ec"
assert_out "--update"; assert_out "--email"; assert_out "--version"; assert_out "--worker-port"; assert_out "--non-interactive"
assert_out "Einzeiler:"; assert_out "raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh"

t "unbekannte Option"
reset_state
ec=$(run_installer --bogus); assert_exit 1 "$ec"; assert_out "Unbekannte Option"

t "--id ungültig / belegt (CT)"
reset_state
ec=$(run_installer --id abc --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige Container-ID"
reset_state
ec=$(run_installer --id 50 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige Container-ID"
reset_state
echo "150 stopped admidio" >> "$HS/ct_list"; echo "stopped" > "$HS/ct_150.status"; echo "admidio" > "$HS/ct_150.hostname"
ec=$(run_installer --id 150 --non-interactive); assert_exit 1 "$ec"; assert_out "bereits belegt"

t "--id belegt (VM)"
reset_state
echo "150 VerkaufBareInstanz stopped 4096 32.00 0" >> "$HS/qm_list"
ec=$(run_installer --id 150 --non-interactive); assert_exit 1 "$ec"; assert_out "bereits belegt"

t "--cores / --memory / --disk / --swap ungültig"
reset_state
ec=$(run_installer --cores abc --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige CPU-Anzahl"
reset_state
ec=$(run_installer --memory 256 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige RAM-Größe"
reset_state
ec=$(run_installer --disk 2 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige Disk-Größe"
reset_state
ec=$(run_installer --swap -1 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige Swap-Größe"

t "--ip / --gateway ungültig"
reset_state
ec=$(run_installer --ip 10.0.0.5 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige statische IP"
reset_state
ec=$(run_installer --ip 999.0.0.5/24 --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige statische IP"
reset_state
ec=$(run_installer --gateway 10.0.0.1 --non-interactive); assert_exit 1 "$ec"; assert_out "braucht --static-ip"
reset_state
ec=$(run_installer --ip 10.0.0.5/24 --gateway nope --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültiges Gateway"

t "--port / --worker-port ungültig"
reset_state
ec=$(run_installer --port abc --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültiger Web-Port"
reset_state
ec=$(run_installer --port 3100 --worker-port 3100 --non-interactive); assert_exit 1 "$ec"; assert_out "unterschiedlich"

t "--email / --version ungültig"
reset_state
ec=$(run_installer --email kaputt --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige Admin-E-Mail"
reset_state
ec=$(run_installer --version 'bad/tag' --non-interactive); assert_exit 1 "$ec"; assert_out "Ungültige App-Version"

t "APP_PASSWORD zu kurz"
reset_state
ec=$(run_installer_env "APP_PASSWORD=short123" --non-interactive --id 150); assert_exit 1 "$ec"; assert_out "mindestens 16 Zeichen"

t "--debug zeigt bash-Trace"
reset_state
ec=$(run_installer --debug --disk 2 --non-interactive); assert_exit 1 "$ec"
assert_out_re '^\+ msg_err'

# ════════════════ B. Frische Installation (Defaults) ════════════════
t "Standard-Installation (non-interactive, Defaults)"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "erfolgreich installiert"
assert_out "http://10.120.5.42:3003/"
assert_out "CTID        : 150"
assert_out "Anmeldung   : E-Mail admin@openreader.local / Initial-Passwort"
assert_out "4 vCPU, 4096 MB RAM, 20 GB Disk"
assert_out "local-lvm (Thin-Pool"
assert_out "Worker-Port : http://10.120.5.42:8081"
assert_out "-- --update --id 150"
assert_out "-- --status --id 150"
assert_out "-- --uninstall --id 150 --yes"
assert_out "Update      : bash -c"
assert_out "Login-Check (admin@openreader.local) → HTTP 200"
assert_out "PWA-Manifest erreichbar"
assert_out "Compute-Worker antwortet"
assert_out "Hinweis:"; assert_out "Registrierung ist standardmäßig geschlossen"
assert_fcontains "$HS/ct_150.create" "openreader"
assert_fcontains "$HS/ct_150.create" "--hostname openreader"
assert_fcontains "$HS/ct_150.create" "--unprivileged 1"
assert_fcontains "$HS/ct_150.create" "--features nesting=1,keyctl=1"
assert_fcontains "$HS/ct_150.create" "--rootfs local-lvm:20"
assert_fcontains "$HS/ct_150.create" "--memory 4096"
assert_fcontains "$HS/ct_150.create" "--cores 4"
assert_fcontains "$HS/ct_150.create" "--swap 2048"
assert_fcontains "$HS/ct_150.create" "--start 1"
assert_fcontains "$HS/ct_150.create" "debian-13-standard_13.6-1_amd64.tar.zst"
assert_fcontains "$HS/ct_150.create" "ip=dhcp"
if [[ "$(cat "$HS/ct_150.onboot" 2>/dev/null)" == "1" ]]; then pass "onboot=1 nach pct set"; else fail "onboot nicht 1"; fi
assert_file "$ENV_MOCK"
assert_fcontains "$ENV_MOCK" "OPENREADER_VERSION=v5.8.1"
assert_fcontains "$ENV_MOCK" "APP_PORT=3003"
assert_fcontains "$ENV_MOCK" "WORKER_PORT=8081"
assert_fcontains "$ENV_MOCK" "BASE_URL=http://10.120.5.42:3003"
assert_fcontains "$ENV_MOCK" "AUTH_TRUSTED_ORIGINS=http://10.120.5.42:3003,http://openreader:3003"
assert_fcontains "$ENV_MOCK" "BOOTSTRAP_ADMIN_EMAIL=admin@openreader.local"
assert_fcontains "$ENV_MOCK" "COMPUTE_WORKER_PUBLIC_URL=http://10.120.5.42:8081"
assert_fcontains "$ENV_MOCK" "ONNX_NUM_THREADS=4"
assert_fregex "$ENV_MOCK" '^AUTH_SECRET=[0-9a-f]{64}$'
assert_fregex "$ENV_MOCK" '^BOOTSTRAP_ADMIN_PASSWORD=[0-9a-f]{32}$'
if [[ "$(stat -c '%a' "$ENV_MOCK" 2>/dev/null)" == "600" ]]; then pass ".env Rechte 600"; else fail ".env Rechte nicht 600"; fi
assert_fcontains "$COMPOSE_MOCK" 'ghcr.io/richardr1126/openreader:${OPENREADER_VERSION}'
assert_fcontains "$COMPOSE_MOCK" "ghcr.io/remsky/kokoro-fastapi-cpu:v0.2.4"
assert_fcontains "$COMPOSE_MOCK" '${APP_PORT}:3003'
assert_fcontains "$COMPOSE_MOCK" '${WORKER_PORT}:8081'
assert_fcontains "$COMPOSE_MOCK" './data:/app/docstore'
assert_fcontains "$COMPOSE_MOCK" 'COMPUTE_TTS_PLAYBACK_SEGMENT_TIMEOUT_MS: "180000"'
assert_fcontains "$COMPOSE_MOCK" '"defaultTtsProvider": "kokoro"'
assert_fcontains "$COMPOSE_MOCK" '"signupPolicy": "closed"'
assert_fcontains "$COMPOSE_MOCK" '"baseUrl": "http://kokoro-tts:8880/v1"'
assert_no_fcontains "$COMPOSE_MOCK" "8880:8880"
assert_no_fcontains "$COMPOSE_MOCK" "8333:8333"
assert_dir "$MK/opt/openreader/data"
assert_file "$UNIT_MOCK"
assert_fcontains "$UNIT_MOCK" "Type=oneshot"
assert_fcontains "$UNIT_MOCK" "RemainAfterExit=yes"
assert_fcontains "$UNIT_MOCK" "WorkingDirectory="
assert_fcontains "$UNIT_MOCK" "ExecStart="
assert_fcontains "$UNIT_MOCK" "docker compose up -d --remove-orphans"
assert_fcontains "$UNIT_MOCK" "ExecStop="
assert_fcontains "$UNIT_MOCK" "docker compose down"
assert_calls 1 "docker-ce"
assert_calls 1 "systemctl restart openreader"
assert_calls 1 "docker compose pull"
assert_file "$HS/stack_running"
assert_file "$HS/images_pulled"
if [[ "$(cat "$HS/ct_150.status" 2>/dev/null)" == "running" ]]; then pass "CT 150 running"; else fail "CT 150 nicht running"; fi
if [[ "$(cat "$HS/installed_pkgs" 2>/dev/null)" == *docker-compose-plugin* ]]; then pass "docker-compose-plugin installiert"; else fail "docker-compose-plugin fehlt"; fi

# ════════════════ C. Optionen ════════════════
t "Installation mit allen Optionen"
reset_state
ec=$(run_installer_env "APP_PASSWORD=BossPassword12345 CT_PASSWORD=rootpw123" --non-interactive --id 151 \
  --cores 4 --memory 3072 --disk 20 --swap 1024 \
  --ip 10.120.5.43/24 --gateway 10.120.5.1 \
  --email boss@example.de --port 3100 --worker-port 8191 --version 5.8.0); assert_exit 0 "$ec"
assert_out "http://10.120.5.43:3100/"
assert_out "E-Mail boss@example.de / Initial-Passwort BossPassword12345"
assert_out "Worker-Port : http://10.120.5.43:8191"
assert_fcontains "$HS/ct_151.create" "--cores 4"
assert_fcontains "$HS/ct_151.create" "--memory 3072"
assert_fcontains "$HS/ct_151.create" "--rootfs local-lvm:20"
assert_fcontains "$HS/ct_151.create" "--swap 1024"
assert_fcontains "$HS/ct_151.create" "ip=10.120.5.43/24"
assert_fcontains "$HS/ct_151.create" "gw=10.120.5.1"
assert_fcontains "$ENV_MOCK" "OPENREADER_VERSION=v5.8.0"
assert_fcontains "$ENV_MOCK" "APP_PORT=3100"
assert_fcontains "$ENV_MOCK" "WORKER_PORT=8191"
assert_fcontains "$ENV_MOCK" "BASE_URL=http://10.120.5.43:3100"
assert_fcontains "$ENV_MOCK" "AUTH_TRUSTED_ORIGINS=http://10.120.5.43:3100,http://openreader:3100"
assert_fcontains "$ENV_MOCK" "BOOTSTRAP_ADMIN_EMAIL=boss@example.de"
assert_fcontains "$ENV_MOCK" "BOOTSTRAP_ADMIN_PASSWORD=BossPassword12345"
assert_fcontains "$ENV_MOCK" "COMPUTE_WORKER_PUBLIC_URL=http://10.120.5.43:8191"

t "ONNX_NUM_THREADS auf 8 begrenzt"
reset_state
ec=$(run_installer --non-interactive --id 150 --cores 12); assert_exit 0 "$ec"
assert_fcontains "$ENV_MOCK" "ONNX_NUM_THREADS=8"

t "Warnung bei knapper Disk (< 16 GB) und im CT (< 2 GB frei)"
reset_state
echo "500000" > "$HS/ct_avail_kb"
ec=$(run_installer --non-interactive --id 150 --disk 12); assert_exit 0 "$ec"
assert_out "Disk 12 GB ist sehr knapp"
assert_out "WARNUNG: nur 488 MB frei auf /"
assert_out "erfolgreich installiert"

t "Version 'latest' bleibt erhalten"
reset_state
ec=$(run_installer --non-interactive --id 150 --version latest); assert_exit 0 "$ec"
assert_fcontains "$ENV_MOCK" "OPENREADER_VERSION=latest"

# ════════════════ D. Storage & Template ════════════════
t "Storage: Thin-Pool fast voll → Fallback auf dir"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        46306168        24820000   65.10%
local-lvm     lvmthin     active       165195776       141400000        23795776   85.60%
ROWS
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local ("
assert_out "Thin-Pool hatte nicht genug Platz/Reserve"
assert_fcontains "$HS/ct_150.create" "--rootfs local:20"

t "Storage: alles zu voll → Abbruch vor pct create"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        70000000         1126168   98.42%
local-lvm     lvmthin     active       165195776       162000000         3195776   98.07%
ROWS
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"
assert_out "Kein Storage hat genug freien Platz für 20 GB"
assert_no_file "$HS/ct_150.create"
assert_no_file "$HS/create_count"

t "Storage: explizit trotz Reserve-Verletzung → Warnung, läuft"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local-lvm     lvmthin     active       165195776       141400000        23795776   85.60%
ROWS
ec=$(run_installer --non-interactive --id 150 --storage local-lvm); assert_exit 0 "$ec"
assert_out "explizit vorgegeben – Reserve-Regel"
assert_fcontains "$HS/ct_150.create" "--rootfs local-lvm:20"

t "Storage: explizit zu klein / unbekannt"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        70000000         1126168   98.42%
ROWS
ec=$(run_installer --non-interactive --id 150 --storage local); assert_exit 1 "$ec"
assert_out "hat nur"
reset_state
ec=$(run_installer --non-interactive --id 150 --storage gibt-es-nicht); assert_exit 1 "$ec"
assert_out "existiert nicht, ist inaktiv"

t "Storage: inaktive Storage wird übersprungen"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
bigthin       lvmthin    inactive       900000000        10000000       890000000    1.11%
local-lvm     lvmthin     active       165195776        20000000       145195776   12.11%
ROWS
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local-lvm"

t "Storage: Bytes-Format (alte PVE-Version)"
reset_state
cat > "$HS/pvesm_rows" <<'ROWS'
Name             Type     Status     Total (Bytes)       Used (Bytes) Available (Bytes)       %
local             dir     active     71126168000        47526168000        23600000000   66.80%
local-lvm     lvmthin     active    177167400000       20000000000       155692564480   12.11%
ROWS
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "Storage automatisch gewählt: local-lvm"

t "Template: arm64-only → Fehler"
reset_state
cat > "$HS/pveam_available" <<'AVAIL'
system          debian-13-standard_13.6-1_arm64.tar.zst
system          debian-12-standard_12.12-1_arm64.tar.zst
AVAIL
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"
assert_out "Kein Debian-Template"

t "Template: Fallback Debian 12"
reset_state
cat > "$HS/pveam_available" <<'AVAIL'
system          debian-12-standard_12.12-1_amd64.tar.zst
AVAIL
rm -f "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_fcontains "$HS/ct_150.create" "debian-12-standard_12.12-1_amd64.tar.zst"

# ════════════════ E. One-Liner-Formen ════════════════
t "One-Liner mit --"
reset_state
ec=$(run_installer_bash_c -- --non-interactive --id 150); assert_exit 0 "$ec"

t "One-Liner ohne Trenner (\$0=--non-interactive)"
reset_state
ec=$(run_installer_bash_c --non-interactive --id 150); assert_exit 0 "$ec"

t "One-Liner mit überzähligen Anführungszeichen"
reset_state
ec=$(run_installer_bash_c --non-interactive '"' --id 150); assert_exit 0 "$ec"

t "Update über One-Liner"
reset_state
ec=$(run_installer_bash_c -- --non-interactive --id 150); assert_exit 0 "$ec"
echo "v5.9.0" > "$HS/latest_tag"
ec=$(run_installer_bash_c -- --update --id 150); assert_exit 0 "$ec"
assert_fcontains "$ENV_MOCK" "OPENREADER_VERSION=v5.9.0"

# ════════════════ F. Update ════════════════
t "Update: neue Version, Konfiguration bleibt erhalten"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
mkdir -p "$MK/opt/openreader/data"
echo "dokument-1" > "$MK/opt/openreader/data/mein-buch.txt"
before=$(/bin/grep -v '^OPENREADER_VERSION=' "$ENV_MOCK" | sha256sum | cut -d' ' -f1)
echo "v5.9.0" > "$HS/latest_tag"
ec=$(run_installer --update --id 150); assert_exit 0 "$ec"
assert_out "Version: v5.8.1 → v5.9.0"
assert_out "Konfiguration erhalten (Hash unverändert"
assert_fcontains "$ENV_MOCK" "OPENREADER_VERSION=v5.9.0"
assert_file "$MK/opt/openreader/data/mein-buch.txt"
assert_file "$MK/opt/openreader/.env.bak"
assert_file "$MK/opt/openreader/docker-compose.yml.bak"
after=$(/bin/grep -v '^OPENREADER_VERSION=' "$ENV_MOCK" | sha256sum | cut -d' ' -f1)
if [[ "$before" == "$after" ]]; then pass "Konfigurations-Hash vorher/nachher identisch"; else fail "Konfigurations-Hash geändert"; fi
assert_no_out "Login-Check"
assert_calls 2 "docker compose pull"

t "Update mit gepinnter Version"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
echo "v5.9.0" > "$HS/latest_tag"
ec=$(run_installer --update --id 150 --version 5.8.0); assert_exit 0 "$ec"
assert_out "Version: v5.8.1 → v5.8.0"
assert_fcontains "$ENV_MOCK" "OPENREADER_VERSION=v5.8.0"

t "Update: Release-API nicht erreichbar → behält Version"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
touch "$HS/release_fail"
ec=$(run_installer --update --id 150); assert_exit 0 "$ec"
assert_out "Release-API nicht erreichbar – behalte Version v5.8.1"
assert_fcontains "$ENV_MOCK" "OPENREADER_VERSION=v5.8.1"

t "Update startet gestoppten CT"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
echo "stopped" > "$HS/ct_150.status"
/bin/sed -i 's|^150 .*|150 stopped openreader|' "$HS/ct_list"
rm -f "$HS/svc_openreader.active" "$HS/stack_running"
ec=$(run_installer --update --id 150); assert_exit 0 "$ec"
assert_out "Starte gestoppten Container 150"
if [[ "$(cat "$HS/ct_150.status" 2>/dev/null)" == "running" ]]; then pass "CT 150 läuft wieder"; else fail "CT 150 nicht gestartet"; fi

t "Update: DHCP-IP-Wechsel aktualisiert BASE_URL + Worker-URL"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
echo "10.120.5.77" > "$HS/ct_ip"
ec=$(run_installer --update --id 150); assert_exit 0 "$ec"
assert_out "CT-IP hat sich geändert"
assert_fcontains "$ENV_MOCK" "BASE_URL=http://10.120.5.77:3003"
assert_fcontains "$ENV_MOCK" "COMPUTE_WORKER_PUBLIC_URL=http://10.120.5.77:8081"
assert_fcontains "$ENV_MOCK" "AUTH_TRUSTED_ORIGINS=http://10.120.5.77:3003,http://openreader:3003"
assert_fcontains "$ENV_MOCK" "AUTH_SECRET="

t "Update: benutzerdefinierte Domain-BASE_URL bleibt erhalten"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
sed -i 's|^BASE_URL=.*|BASE_URL=https://read.example.de|' "$ENV_MOCK"
sed -i 's|^COMPUTE_WORKER_PUBLIC_URL=.*|COMPUTE_WORKER_PUBLIC_URL=https://audio.example.de|' "$ENV_MOCK"
echo "10.120.5.77" > "$HS/ct_ip"
ec=$(run_installer --update --id 150); assert_exit 0 "$ec"
assert_fcontains "$ENV_MOCK" "BASE_URL=https://read.example.de"
assert_fcontains "$ENV_MOCK" "COMPUTE_WORKER_PUBLIC_URL=https://audio.example.de"
assert_no_out "CT-IP hat sich geändert"

t "Update: fehlender CT / fehlende Installation"
reset_state
ec=$(run_installer --update --id 150 --non-interactive); assert_exit 1 "$ec"
assert_out "existiert nicht"
reset_state
echo "150 running openreader" >> "$HS/ct_list"; echo "running" > "$HS/ct_150.status"; echo "openreader" > "$HS/ct_150.hostname"
ec=$(run_installer --update --id 150 --non-interactive); assert_exit 1 "$ec"
assert_out "Keine OpenReader-Installation"

t "Update: pull schlägt fehl → Fehlerkette"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
touch "$HS/pull_fail"
ec=$(run_installer --update --id 150); assert_exit 1 "$ec"
assert_out "docker compose pull fehlgeschlagen"
assert_out "FEHLER"

# ════════════════ G. Status ════════════════
t "Status: laufend, gesund"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --status --id 150); assert_exit 0 "$ec"
assert_out "Container : 150 (openreader)"
assert_out "Zustand   : running"
assert_out "Service   : active (openreader)"
assert_out "HTTP      : 200 → http://10.120.5.42:3003/"
assert_out "Worker    : 200 → http://10.120.5.42:8081/health/live"
assert_out "Version   : v5.8.1"

t "Status: CT gestoppt → exit 1"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
echo "stopped" > "$HS/ct_150.status"
ec=$(run_installer --status --id 150); assert_nonzero "$ec"
assert_out "Zustand   : stopped"

t "Status: HTTP kaputt → exit 1"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
touch "$HS/http_fail"
ec=$(run_installer --status --id 150); assert_nonzero "$ec"
assert_out "HTTP      : 000"

t "Status: automatisch per Hostname gefunden"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --status); assert_exit 0 "$ec"
assert_out "automatisch gefunden"

t "Status: unbekannter CT"
reset_state
ec=$(run_installer --status --id 199 --non-interactive); assert_exit 1 "$ec"
assert_out "existiert nicht"

# ════════════════ H. Uninstall ════════════════
t "Uninstall: Schutz ohne --yes"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --uninstall --id 150 --non-interactive); assert_exit 1 "$ec"
assert_out "benötigt --yes"
assert_file "$HS/ct_150.status"

t "Uninstall mit --yes"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --uninstall --id 150 --yes --non-interactive); assert_exit 0 "$ec"
assert_out "entfernt"
assert_no_file "$HS/ct_150.status"
assert_no_file "$HS/ct_150.create"

t "Uninstall: unbekannter CT"
reset_state
ec=$(run_installer --uninstall --id 199 --yes --non-interactive); assert_exit 1 "$ec"
assert_out "existiert nicht"

# ════════════════ I. Idempotenz & --force ════════════════
t "Erneuter Lauf auf bestehendem CT → Update"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
echo "v5.9.0" > "$HS/latest_tag"
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "existiert bereits"
assert_out "Version: v5.8.1 → v5.9.0"
if [[ "$(cat "$HS/create_count" 2>/dev/null)" == "1" ]]; then pass "kein zweites pct create"; else fail "pct create erneut ausgeführt"; fi

t "Installation ohne --id findet eigenen CT per Hostname"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
echo "v5.9.0" > "$HS/latest_tag"
ec=$(run_installer --non-interactive); assert_exit 0 "$ec"
assert_out "Bestehende Installations-Container 150 (openreader) gefunden"
assert_out "Version: v5.8.1 → v5.9.0"

t "--force non-interactive ohne --yes → Fehler"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --non-interactive --id 150 --force); assert_exit 1 "$ec"
assert_out "benötigt --yes"

t "--force mit --yes → neu installieren"
reset_state
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
ec=$(run_installer --non-interactive --id 150 --force --yes); assert_exit 0 "$ec"
assert_out "Alter Container 150 entfernt"
if [[ "$(cat "$HS/create_count" 2>/dev/null)" == "2" ]]; then pass "pct create erneut ausgeführt (create_count=2)"; else fail "kein zweiter create (create_count=$(cat "$HS/create_count" 2>/dev/null))"; fi

t "nächste freie ID überspringt belegten CT"
reset_state
echo "150 stopped admidio" >> "$HS/ct_list"; echo "stopped" > "$HS/ct_150.status"; echo "admidio" > "$HS/ct_150.hostname"
ec=$(run_installer --non-interactive); assert_exit 0 "$ec"
assert_out "CTID        : 151"
assert_fcontains "$HS/ct_151.create" "--hostname openreader"

# ════════════════ J. Fehlerkette & Diagnose ════════════════
t "pct create schlägt fehl → vollständige Fehlerkette"
reset_state
touch "$HS/create_fail"
ec=$(run_installer --non-interactive --id 150); assert_nonzero "$ec"
assert_out "FEHLER"
assert_out "Exit-Code : 255"
assert_out "Phase     : Container-Erstellung"
assert_out "CTID      : 150"
assert_out "Befehl    : pct create"
assert_out "Logdatei  :"

t "docker compose config schlägt fehl → Diagnose"
reset_state
touch "$HS/compose_config_fail"
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"
assert_out "docker compose config meldet Fehler"
assert_out "FEHLER"

t "systemd-Start schlägt fehl → Diagnose"
reset_state
touch "$HS/systemctl_fail"
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"
assert_out "Service openreader ist NICHT aktiv"
assert_out "---- Diagnose ----"

t "pull schlägt bei frischer Installation 3× fehl"
reset_state
echo "always" > "$HS/pull_fail"
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"
assert_out "docker compose pull fehlgeschlagen"
assert_out "Versuch 3/3"

t "pull: einmaliger Fehler → Retry klappt"
reset_state
echo "once" > "$HS/pull_fail"
ec=$(run_installer --non-interactive --id 150); assert_exit 0 "$ec"
assert_out "Versuch 1/3"
assert_out "erfolgreich installiert"

t "Login-Check 401 → Fehler"
reset_state
touch "$HS/login_fail"
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"
assert_out "Login-Check mit Initial-Passwort fehlgeschlagen"

t "HTTP-Check kaputt → Fehler"
reset_state
touch "$HS/http_fail"
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"
assert_out "Web-UI antwortet nach 900 s nicht auf Port 3003"

t "Worker-Check kaputt → Fehler"
reset_state
touch "$HS/worker_fail"
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"
assert_out "Compute-Worker antwortet nach 300 s nicht auf Port 8081"

t "apt-Fehler im CT → Fehlerkette"
reset_state
touch "$HS/apt_fail"
ec=$(run_installer --non-interactive --id 150); assert_exit 1 "$ec"
assert_out "apt-get update -qq fehlgeschlagen"
assert_out "Phase     : Docker-Installation"

echo
echo "════════════════════════════════════════════════════════════"
if [[ "${FAILED:-0}" -gt 0 ]]; then
  echo "ERGEBNIS: FEHLGESCHLAGEN ($FAILED Fehler, $PASSED grün)"
  exit 1
fi
echo "ERGEBNIS: ALLE CASES GRÜN ($PASSED Assertions)"
exit 0
