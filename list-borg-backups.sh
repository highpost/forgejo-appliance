#!/bin/zsh

setopt ERR_EXIT
setopt PIPE_FAIL

# run script from the appliance root directory
SCRIPT_DIR="${0:A:h}"
cd "$SCRIPT_DIR"

source "./config.env"
source "./utils.sh"

usage() {
    cat <<'EOF'
Usage: ./list-borg-backups.sh [OPTIONS] [archive_name]

Lists remote Borg backup archives with original, compressed and unique
(deduplicated) sizes plus the repository total on disk.

If an archive_name is provided, displays that archive's summary and a
per-file breakdown (including chunk counts).

Common options:
  --last N              Show only the last N archives
  --first N             Show only the first N archives
  -a, --glob-archives P Filter archives matching glob pattern P
  --iec                 Format sizes using binary IEC units (KiB/MiB/GiB)
  -h, --help            Show this help message
EOF
}

format_repo_info() {
    local use_iec="$1"
    python3 -c '
import json
import sys

use_iec = sys.argv[1] == "1"

def fmt_size(num_bytes):
    base = 1024.0 if use_iec else 1000.0
    units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"] if use_iec else ["B", "kB", "MB", "GB", "TB", "PB"]
    val = float(num_bytes or 0)
    for unit in units:
        if abs(val) < base or unit == units[-1]:
            if unit == "B":
                return f"{int(val)} B"
            return f"{val:.2f} {unit}"
        val /= base

def fmt_time(ts):
    if not ts:
        return "-"
    return ts.replace("T", " ").split(".")[0]

data = json.load(sys.stdin)
archives = data.get("archives", [])
cache_stats = data.get("cache", {}).get("stats", {})

if not archives:
    print("No archives found in repository.")
else:
    name_width = max(24, max(len(a.get("name", "")) for a in archives))
    header = "{:<{w}}  {:<19}  {:>11}  {:>11}  {:>11}".format(
        "ARCHIVE", "DATE", "ORIGINAL", "COMPRESSED", "UNIQUE", w=name_width
    )
    rule = "-" * len(header)
    print(header)
    print(rule)

    for a in archives:
        name = a.get("name", "")
        start = fmt_time(a.get("start", ""))
        stats = a.get("stats", {})
        orig = fmt_size(stats.get("original_size", 0))
        comp = fmt_size(stats.get("compressed_size", 0))
        uniq = fmt_size(stats.get("deduplicated_size", 0))
        print(f"{name:<{name_width}}  {start:<19}  {orig:>11}  {comp:>11}  {uniq:>11}")

    print(rule)
    label = f"Repository total ({len(archives)} shown):"
    label_width = name_width + 2 + 19
    tot_orig = fmt_size(cache_stats.get("total_size", 0))
    tot_comp = fmt_size(cache_stats.get("total_csize", 0))
    tot_uniq = fmt_size(cache_stats.get("unique_csize", 0))
    print(f"{label:<{label_width}}  {tot_orig:>11}  {tot_comp:>11}  {tot_uniq:>11}  (on disk)")

    uniq_chunks = cache_stats.get("total_unique_chunks", 0)
    tot_chunks = cache_stats.get("total_chunks", 0)
    print(f"Chunks: {uniq_chunks:,} unique / {tot_chunks:,} total")
' "$use_iec"
}

format_archive_detail() {
    local use_iec="$1"
    local info_file="$2"
    local files_file="$3"
    python3 - "$use_iec" "$info_file" "$files_file" <<'EOF'
import json
import sys

use_iec = sys.argv[1] == "1"
info_path = sys.argv[2]
files_path = sys.argv[3]

def fmt_size(num_bytes):
    base = 1024.0 if use_iec else 1000.0
    units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"] if use_iec else ["B", "kB", "MB", "GB", "TB", "PB"]
    val = float(num_bytes or 0)
    for unit in units:
        if abs(val) < base or unit == units[-1]:
            if unit == "B":
                return f"{int(val)} B"
            return f"{val:.2f} {unit}"
        val /= base

def fmt_time(ts):
    if not ts:
        return "-"
    return ts.replace("T", " ").split(".")[0]

with open(info_path, "r", encoding="utf-8") as f:
    info = json.load(f)

archives = info.get("archives", [])
if archives:
    a = archives[0]
    stats = a.get("stats", {})
    duration = a.get("duration", 0.0)
    print(f"Archive:    {a.get('name', '')}  ({fmt_time(a.get('start', ''))}, {duration:.2f}s)")
    print(
        f"Summary:    Original {fmt_size(stats.get('original_size', 0))}  |  "
        f"Compressed {fmt_size(stats.get('compressed_size', 0))}  |  "
        f"Unique {fmt_size(stats.get('deduplicated_size', 0))}"
    )
    print("")

entries = []
with open(files_path, "r", encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if line:
            entries.append(json.loads(line))

if not entries:
    print("No files found in archive.")
    sys.exit(0)

path_width = max(24, max(len(e.get("path", "")) for e in entries))
header = (
    f"{'FILE':<{path_width}}  {'ORIGINAL':>11}  {'COMPRESSED':>11}  "
    f"{'UNIQUE':>11}  {'CHUNKS (UNIQ/TOT)':>17}"
)
rule = "-" * len(header)
print(header)
print(rule)

for e in entries:
    path = e.get("path", "")
    orig = fmt_size(e.get("size", 0))
    comp = fmt_size(e.get("csize", 0))
    uniq = fmt_size(e.get("dcsize", 0))
    chunks = f"{e.get('unique_chunks', 0):,} / {e.get('num_chunks', 0):,}"
    print(f"{path:<{path_width}}  {orig:>11}  {comp:>11}  {uniq:>11}  {chunks:>17}")
EOF
}

main() {
    local use_iec=0
    local has_filter=0
    local target_archive=""
    local borg_args=()

    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                usage
                exit 0
                ;;
            --iec)
                use_iec=1
                borg_args+=("$1")
                shift
                ;;
            -a|--glob-archives|-P|--prefix)
                has_filter=1
                if [ $# -lt 2 ]; then
                    log_err "Option '$1' requires an argument."
                    exit 1
                fi
                borg_args+=("$1" "$2")
                shift 2
                ;;
            --glob-archives=*|--prefix=*)
                has_filter=1
                borg_args+=("$1")
                shift
                ;;
            --sort-by|--first|--last|--lock-wait|--umask|--remote-path|--upload-ratelimit|--remote-ratelimit|--upload-buffer|--remote-buffer|--debug-topic|--debug-profile|--rsh)
                if [ $# -lt 2 ]; then
                    log_err "Option '$1' requires an argument."
                    exit 1
                fi
                borg_args+=("$1" "$2")
                shift 2
                ;;
            -*)
                borg_args+=("$1")
                shift
                ;;
            *)
                if [ -n "$target_archive" ]; then
                    log_err "Unexpected extra argument: $1"
                    usage >&2
                    exit 1
                fi
                target_archive="$1"
                shift
                ;;
        esac
    done

    validate_borg_prerequisites
    log_info "Querying remote backups from: $BORG_REPO"
    echo ""

    if [ -n "$target_archive" ]; then
        if [[ "$target_archive" != ::* ]]; then
            target_archive="::$target_archive"
        fi

        local tmp_dir
        tmp_dir="$(mktemp -d)"
        {
            borg info "${borg_args[@]}" --json "$target_archive" > "$tmp_dir/info.json"
            borg list "${borg_args[@]}" --json-lines \
                --format '{size}{csize}{dsize}{dcsize}{num_chunks}{unique_chunks}{path}' \
                "$target_archive" > "$tmp_dir/files.jsonl"
            format_archive_detail "$use_iec" "$tmp_dir/info.json" "$tmp_dir/files.jsonl"
        } always {
            rm -rf "$tmp_dir"
        }
    else
        if [ "$has_filter" -eq 0 ]; then
            borg_args+=(--glob-archives '*')
        fi

        local info_json
        info_json="$(borg info "${borg_args[@]}" --json)"
        printf '%s\n' "$info_json" | format_repo_info "$use_iec"
    fi

    echo ""
}

main "$@"
