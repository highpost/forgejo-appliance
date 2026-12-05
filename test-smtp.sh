#!/bin/zsh

setopt ERR_EXIT

source "./config.env"
source "./utils.sh"

if ! orb exec -m "$FORGEJO_VM" true >/dev/null 2>&1; then
    log_err "VM '$FORGEJO_VM' is not running. Run './build-appliance.sh' first."
    exit 1
fi

log_info "Sending test email via Forgejo SMTP..."

orb exec -m "$FORGEJO_VM" sudo -u forgejo     \
    /home/forgejo/bin/forgejo admin sendmail  \
    --config /etc/forgejo/app.ini             \
    --title "Infrastructure Test Alert"       \
    --content "Forgejo notifications are reaching your primary routing pool."

log_info "Test email sent."
