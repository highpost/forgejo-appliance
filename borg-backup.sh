#!/bin/zsh

setopt ERR_EXIT
setopt PIPE_FAIL

# run script from the appliance root directory
SCRIPT_DIR="${0:A:h}"
cd "$SCRIPT_DIR"

source "./config.env"
source "./utils.sh"

main() {
    local skip_extract=0
    local custom_archive=""

    while [ $# -gt 0 ]; do
        case "$1" in
            --skip-extract)
                skip_extract=1
                shift
                ;;
            -*)
                log_err "Unknown option: $1"
                echo "Usage: ./borg-backup.sh [--skip-extract] [archive_name]" >&2
                exit 1
                ;;
            *)
                if [ -n "$custom_archive" ]; then
                    log_err "Unexpected extra argument: $1"
                    echo "Usage: ./borg-backup.sh [--skip-extract] [archive_name]" >&2
                    exit 1
                fi
                custom_archive="$1"
                shift
                ;;
        esac
    done

    validate_borg_prerequisites

    if [ "$skip_extract" -eq 0 ]; then
        if is_vm_running; then
            extract_forgejo_backup
        else
            log_info "VM '$FORGEJO_VM' is not running. Using existing host backup bundles if present."
        fi
    fi

    if [ ! -f "./forgejo-backup.tar" ] || [ ! -f "./forgejo-db.sql" ]; then
        log_err "Backup bundles (./forgejo-backup.tar and ./forgejo-db.sql) not found on host."
        exit 1
    fi

    log_info "Creating Borg snapshot."
    local archive_target="${custom_archive:-$BORG_ARCHIVE_NAME}"
    if [ -z "$archive_target" ]; then
        archive_target="::{now:%Y-%m-%d}"
    fi
    if [[ "$archive_target" != *"::"* ]]; then
        archive_target="::$archive_target"
    fi

    borg create --stats --compression auto,zstd "$archive_target" ./forgejo-backup.tar ./forgejo-db.sql

    if [ -z "$custom_archive" ]; then
        local prune_flags=()
        if [ -n "$BORG_RETENTION_POLICY" ]; then
            prune_flags=(${=BORG_RETENTION_POLICY})
            log_info "Pruning old archives with custom policy: $BORG_RETENTION_POLICY"
        else
            [ -n "$BORG_KEEP_DAILY" ]   && prune_flags+=(--keep-daily="$BORG_KEEP_DAILY")
            [ -n "$BORG_KEEP_WEEKLY" ]  && prune_flags+=(--keep-weekly="$BORG_KEEP_WEEKLY")
            [ -n "$BORG_KEEP_MONTHLY" ] && prune_flags+=(--keep-monthly="$BORG_KEEP_MONTHLY")
            [ -n "$BORG_KEEP_YEARLY" ]  && prune_flags+=(--keep-yearly="$BORG_KEEP_YEARLY")
            log_info "Pruning old archives (keeping ${BORG_KEEP_DAILY:-0} daily, ${BORG_KEEP_WEEKLY:-0} weekly, ${BORG_KEEP_MONTHLY:-0} monthly)..."
        fi

        borg prune "${prune_flags[@]}"
    fi

    log_info "Borg backup complete."
}

main "$@"
