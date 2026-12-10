#!/bin/zsh

setopt ERR_EXIT

# logging helpers
log_info() {
    echo "[$(date +'%H:%M:%S')] ℹ️  $*"
}

log_err() {
    echo "[$(date +'%H:%M:%S')] ❌ ERROR: $*" >&2
}

if [ -n "$SSH_CLIENT" ] || [ -n "$SSH_TTY" ]; then
    log_err "Execution blocked. The macOS Security Framework prevents Keychain write access via SSH."
    exit 1
fi

validate_borg_prerequisites() {
    if ! command -v borg >/dev/null 2>&1; then
        log_err "BorgBackup is not installed on the macOS host. Run 'brew install borgbackup' first."
        exit 1
    fi

    if [ -z "$BORG_REPO" ]; then
        log_err "BORG_REPO is not set. Configure BORG_REPO in config.env."
        exit 1
    fi
    export BORG_REPO

    if [ -n "$BORG_REMOTE_PATH" ]; then
        export BORG_REMOTE_PATH
    fi

    # ensure Borg passphrase command is configured without leaking secrets into the environment
    if [ -z "$BORG_PASSCOMMAND" ] && [ -z "$BORG_PASSPHRASE" ]; then
        if ! security find-generic-password -s "$BORG_PASSPHRASE_KEY" >/dev/null 2>&1; then
            log_err "Borg passphrase not found in Apple Keychain (service '$BORG_PASSPHRASE_KEY')."
            log_err "Run './store-borg-passphrase.sh' to store your passphrase in Keychain."
            exit 1
        fi
        export BORG_PASSCOMMAND="security find-generic-password -s $BORG_PASSPHRASE_KEY -w"
    fi
}

# check whether the configured OrbStack VM is currently running
is_vm_running() {
    command -v orb >/dev/null 2>&1 || return 1
    local vm_list
    vm_list="$(orb list 2>/dev/null)" || return 1
    printf '%s\n' "$vm_list" | awk -v vm="$FORGEJO_VM" '$1 == vm && $2 == "running" { found=1 } END { exit !found }'
}

# dump the Forgejo repository archive and PostgreSQL database from the VM to the macOS host
# usage: extract_forgejo_backup [--keep-stopped]
extract_forgejo_backup() {
    setopt LOCAL_OPTIONS NO_ERR_EXIT ERR_RETURN

    local keep_stopped=0
    if [[ "$1" == "--keep-stopped" ]]; then
        keep_stopped=1
    fi

    local forgejo_was_active=0
    if [ "$keep_stopped" -eq 0 ]; then
        if orb exec -m "$FORGEJO_VM" sudo systemctl is-active --quiet forgejo; then
            forgejo_was_active=1
        fi
    fi

    local tmp_tar="./forgejo-backup.tar.tmp.$$"
    local tmp_sql="./forgejo-db.sql.tmp.$$"
    local restart_failed=0

    {
        if [ "$keep_stopped" -eq 1 ]; then
            # halt both the reverse proxy and Forgejo before teardown
            orb exec -m "$FORGEJO_VM" sudo systemctl stop tsbridge
            orb exec -m "$FORGEJO_VM" sudo systemctl stop forgejo
        elif [ "$forgejo_was_active" -eq 1 ]; then
            # briefly quiesce Forgejo for a consistent repository and database snapshot
            log_info "Temporarily stopping Forgejo service for consistent backup..."
            orb exec -m "$FORGEJO_VM" sudo systemctl stop forgejo
        fi

        # remove any leftover files from previous aborted runs
        orb exec -m "$FORGEJO_VM" sudo rm -f /tmp/forgejo-backup.tar /tmp/forgejo-db.sql

        # bundle the application data and repositories (uncompressed and sorted for Borg deduplication)
        log_info "Extracting Forgejo repository archive and logical database dump..."
        orb exec -m "$FORGEJO_VM" sudo tar --sort=name -cf /tmp/forgejo-backup.tar -C /var/lib/forgejo .

        # extract the raw database layout natively using pg_dump IF the database exists
        if orb exec -m "$FORGEJO_VM" sudo -u postgres psql -lqt | cut -d \| -f 1 | grep -w forgejo >/dev/null; then
            orb exec -m "$FORGEJO_VM" sudo -u postgres pg_dump -d forgejo -F p -f /tmp/forgejo-db.sql
        else
            log_info "'forgejo' database does not exist yet. Creating an empty fallback file."
            orb exec -m "$FORGEJO_VM" sudo touch /tmp/forgejo-db.sql
        fi

        # pull backup bundle files atomically to the Mac host
        orb exec -m "$FORGEJO_VM" sudo cat /tmp/forgejo-backup.tar > "$tmp_tar"
        orb exec -m "$FORGEJO_VM" sudo cat /tmp/forgejo-db.sql > "$tmp_sql"

        mv "$tmp_tar" "./forgejo-backup.tar"
        mv "$tmp_sql" "./forgejo-db.sql"
    } always {
        setopt NO_ERR_RETURN
        rm -f "$tmp_tar" "$tmp_sql"
        orb exec -m "$FORGEJO_VM" sudo rm -f /tmp/forgejo-backup.tar /tmp/forgejo-db.sql >/dev/null 2>&1 || true

        if [ "$keep_stopped" -eq 0 ] && [ "$forgejo_was_active" -eq 1 ]; then
            log_info "Restarting Forgejo service..."
            if orb exec -m "$FORGEJO_VM" sudo systemctl start forgejo; then
                local wait_attempt
                for wait_attempt in {1..30}; do
                    if orb exec -m "$FORGEJO_VM" sudo test -S /run/forgejo/forgejo.sock; then
                        break
                    fi
                    sleep 1
                done

                if orb exec -m "$FORGEJO_VM" sudo test -S /run/forgejo/forgejo.sock; then
                    orb exec -m "$FORGEJO_VM" sudo chmod 755 /run/forgejo
                    orb exec -m "$FORGEJO_VM" sudo chmod 666 /run/forgejo/forgejo.sock
                else
                    log_err "Forgejo restarted but failed to initialize /run/forgejo/forgejo.sock."
                    restart_failed=1
                fi
            else
                log_err "Failed to restart Forgejo service after backup."
                restart_failed=1
            fi
        fi
    }

    if [ "$restart_failed" -ne 0 ]; then
        return 1
    fi
}
