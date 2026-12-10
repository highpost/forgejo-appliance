# Forgejo Git Appliance for macOS

Forgejo is a powerful and lightweight GitHub clone written in Go. This project is an opinionated blueprint for deploying Forgejo in an OrbStack VM on a Mac using Ubuntu Server, Apple Keychain, PostgreSQL and Tailscale. The goal is to provide something more like a distributed private workgroup server than a public website. You can host the appliance on a home/office Mac, and then colleagues can access it from anywhere in the world through Tailscale and Google Social Auth. Finally, we provide an optional backup workflow based on BorgBackup and rsync.net.

Four architectural choices distinguish this blueprint: native `systemd` service orchestration inside a disposable Ubuntu VM, UNIX domain sockets for all internal communication (zero exposed TCP ports), `tsbridge` for clean Tailscale HTTPS ingress with automatic Let's Encrypt certificates and deep integration with Apple Keychain for both credential and runtime cryptographic state management. See the [Architecture](#architecture) diagram for a visual overview.

While this blueprint is tailored for Forgejo, it can also serve as a pattern for hosting other server applications like Nextcloud, Wiki.js, BookStack or Jellyfin. Most of the work would be in modifying [`forgejo-appliance.yml`](./forgejo-appliance.yml).

## Table of Contents

- [Forgejo Git Appliance for macOS](#forgejo-git-appliance-for-macos)
  - [Table of Contents](#table-of-contents)
  - [User Requirements](#user-requirements)
    - [End Users](#end-users)
    - [Administrator](#administrator)
  - [Deployment Guide](#deployment-guide)
    - [`tsbridge` Configuration](#tsbridge-configuration)
      - [1. Enable Tailscale MagicDNS](#1-enable-tailscale-magicdns)
      - [2. Configure Tailscale ACLs \& Define a Server Tag](#2-configure-tailscale-acls--define-a-server-tag)
      - [3. Generate a Tailscale OAuth Client Secret](#3-generate-a-tailscale-oauth-client-secret)
      - [4. Store the Tailscale OAuth Client Secret](#4-store-the-tailscale-oauth-client-secret)
      - [5. Enable HTTPS](#5-enable-https)
    - [Modify the Configuration Files](#modify-the-configuration-files)
    - [Forgejo Configuration](#forgejo-configuration)
      - [Store the Forgejo Administrator Password](#store-the-forgejo-administrator-password)
      - [Google SMTP Server Setup](#google-smtp-server-setup)
        - [Create an Email Alias](#create-an-email-alias)
        - [Generate an App Password](#generate-an-app-password)
    - [Build the Appliance: `build-appliance.sh`](#build-the-appliance-build-appliancesh)
    - [Tear Down the Appliance: `teardown-appliance.sh`](#tear-down-the-appliance-teardown-appliancesh)
    - [Configure Google Social Auth](#configure-google-social-auth)
    - [Maintenance Procedures](#maintenance-procedures)
  - [Onboarding Guide](#onboarding-guide)
    - [Admin Steps](#admin-steps)
    - [New User Steps](#new-user-steps)
  - [Git Example](#git-example)
  - [Backup Guide (optional)](#backup-guide-optional)
    - [Install BorgBackup](#install-borgbackup)
    - [Register Your Borg Repo with Your rsync.net Account](#register-your-borg-repo-with-your-rsyncnet-account)
    - [Configuring the Retention Policy](#configuring-the-retention-policy)
    - [Backup Workflow](#backup-workflow)
      - [Manual Backups](#manual-backups)
      - [Automatic Backups](#automatic-backups)
    - [Using Borg Backups](#using-borg-backups)
      - [Listing](#listing)
      - [Restoring](#restoring)
  - [Testing Guide](#testing-guide)
    - [Verify the Deployment: `test-appliance.sh`](#verify-the-deployment-test-appliancesh)
    - [Send a Test Email to Verify the SMTP Configuration](#send-a-test-email-to-verify-the-smtp-configuration)
    - [Verify Backups](#verify-backups)
    - [Connecting to an OrbStack VM](#connecting-to-an-orbstack-vm)
    - [DNS Workaround](#dns-workaround)
    - [Stacked Tailscale Nodes](#stacked-tailscale-nodes)
  - [Implementation Notes](#implementation-notes)
    - [Architecture](#architecture)
      - [Why an OrbStack VM Instead of a Container?](#why-an-orbstack-vm-instead-of-a-container)
      - [Local Backups vs. Remote Borg Backups](#local-backups-vs-remote-borg-backups)
    - [Files](#files)
      - [Provisioning \& Lifecycle](#provisioning--lifecycle)
      - [Backup \& Restore (Optional)](#backup--restore-optional)
      - [Local Backup Files](#local-backup-files)
    - [Tech Stack](#tech-stack)
      - [Why PostgreSQL instead of SQLite?](#why-postgresql-instead-of-sqlite)
      - [Why `tsbridge` instead of `tailscaled` + a Reverse Proxy?](#why-tsbridge-instead-of-tailscaled--a-reverse-proxy)
    - [Secrets Management with Apple Keychain](#secrets-management-with-apple-keychain)
      - [Why Store Runtime Cryptography in Keychain?](#why-store-runtime-cryptography-in-keychain)
      - [Backing Up Static Secrets to iCloud via Apple Passwords](#backing-up-static-secrets-to-icloud-via-apple-passwords)
    - [Accounts and Privilege Separation](#accounts-and-privilege-separation)
    - [Google Social Auth \& User Provisioning](#google-social-auth--user-provisioning)
    - [Tailscale, OAuth, and TLS Details](#tailscale-oauth-and-tls-details)
    - [MagicDNS Collision Mitigation](#magicdns-collision-mitigation)
    - [Issues](#issues)

---

## User Requirements

This appliance is designed as a private workgroup server with distinct requirements for end users and the appliance administrator:

### End Users

* **Tailscale Tailnet membership:** Every user must belong to your tailnet to reach the Forgejo web interface and Git HTTPS endpoints.
* **Google account:** End users must have a Google account (either a personal `@gmail.com` address or a Google Workspace account) for Google Social Auth, which is used by both Tailscale and Forgejo.

### Administrator

* **Google Workspace account:** Required for outbound Gmail SMTP notifications and for managing the free Google Cloud Console project used by Google Social Auth.
* **rsync.net account (optional):** Required for automated, offsite Borg backups (see [Backup Guide (optional)](#backup-guide-optional)).

---

## Deployment Guide

> **Note:** All host scripts must be run from a *local macOS terminal* (not over SSH) so they can access Apple Keychain. See [Architecture](#architecture) and [Implementation Notes](#implementation-notes) for an explanation.

### `tsbridge` Configuration

#### 1. Enable Tailscale MagicDNS

1. Open the [Tailscale Admin Console](https://login.tailscale.com/admin).
2. Navigate to **DNS** → **Enable MagicDNS**.

#### 2. Configure Tailscale ACLs & Define a Server Tag

1. Open the [Tailscale Admin Console](https://login.tailscale.com/admin/acls) and navigate to **Access Controls**.
2. Add a server tag under `tagOwners` (replacing `YOUR_SERVER_TAG` with a tag name of your choice, e.g., `myservers`):

   ```json
   {
     "tagOwners": {
       "tag:YOUR_SERVER_TAG": ["autogroup:admin"]
     }
   }
   ```

#### 3. Generate a Tailscale OAuth Client Secret

1. Open the [Tailscale Admin Console](https://login.tailscale.com/admin) and navigate to **Settings** → **Trust credentials** → **+ Credential**.
2. Under **Settings**:
   * Select **OAuth client**.
   * Set **Description** to `Forgejo git server` and click **Continue**.
3. Under **Scopes**:
   * **Devices → Core:** Select **Read + Write**, then select `tag:YOUR_SERVER_TAG` *(the tag menu appears after selecting Read + Write)*.
   * **Keys → Auth Keys:** Select **Read + Write**, then select `tag:YOUR_SERVER_TAG`.
4. Click **Generate credential**.
5. Copy the **Client ID** into [`config.env`](./config.env) (`TS_OAUTH_CLIENT_ID`).
6. Copy the **OAuth Client Secret** (`tskey-client-...`) to the clipboard for the next step.

#### 4. Store the Tailscale OAuth Client Secret

1. Run the secret storage script on your macOS host:
   ```zsh
   ./store-ts-oauth-client-secret.sh
   ```
2. Paste the OAuth Client Secret when prompted.

#### 5. Enable HTTPS

1. Open the [Tailscale Admin Console](https://login.tailscale.com/admin).
2. Navigate to **DNS** → **HTTPS Certificates** (or **Settings** → **Certificates** / **HTTPS**).
3. Click **Enable HTTPS Certificates**.

### Modify the Configuration Files

Update the placeholder values in [`config.env`](./config.env) and [`forgejo-appliance.yml`](./forgejo-appliance.yml):

* [`config.env`](./config.env):
  * **Required:**
    * `TS_MACHINE_NAME="YOUR_TAILSCALE_MACHINE_NAME"`
    * `TS_TAILNET="YOUR_TAILNET_DOMAIN"`
    * `TS_OAUTH_CLIENT_ID="YOUR_TAILNET_OAUTH_ID"`
    * `FORGEJO_ADMIN_EMAIL="YOUR_ADMIN_EMAIL"`
  * **Optional (for remote backups):**
    * `BORG_REPO="YOUR_RSYNCNET_ACCOUNT@YOUR_RSYNCNET_ACCOUNT.rsync.net:forgejo-appliance-backup"` (see [Backup Guide (optional)](#backup-guide-optional))
    * `BORG_REMOTE_PATH="borg14"` *(required for rsync.net; leave empty for non-rsync.net SSH servers)*
* [`forgejo-appliance.yml`](./forgejo-appliance.yml):
  * `tsbridge.toml` section:
    * `[tailscale]`
      * `default_tags = ["tag:YOUR_SERVER_TAG"]`
    * `[[services]]`
      * `name        = "YOUR_TAILSCALE_MACHINE_NAME"`
      * `hostname    = "YOUR_TAILSCALE_MACHINE_NAME"`
  * `app.ini` section:
    * `[server]`
      * `DOMAIN      = YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN`
      * `ROOT_URL    = https://YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN/`
    * `[mailer]`
      * `FROM        = "Forgejo notification" <YOUR_EMAIL_ALIAS>`
      * `USER        = YOUR_GOOGLE_WORKSPACE_USERNAME`
      * `PASSWD      = YOUR_GOOGLE_APP_PASSWORD`

### Forgejo Configuration

#### Store the Forgejo Administrator Password

Generate a strong password for `forgejo-admin` (e.g., `openssl rand -base64 24`), save a copy in your password manager, and store it in Apple Keychain:

```zsh
./store-forgejo-admin-password.sh
```

#### Google SMTP Server Setup

##### Create an Email Alias

1. Open Google Admin → **Directory → Users** and click your primary admin account.
2. Open **User information → Alternate emails** and add an alias (e.g., `forgejo-noreply@example.com`).
3. Open [Gmail](https://mail.google.com) signed in as your primary Workspace admin account, go to **⚙️ → See all settings → Accounts → Send mail as → Add another email address**, enter the alias with **Treat as an alias** checked, and click **Next Step** *(without this step, `smtp.gmail.com` rewrites outbound `From:` headers back to your primary Workspace address)*.
4. Set `FROM` in [`forgejo-appliance.yml`](./forgejo-appliance.yml) to use this alias.

##### Generate an App Password

1. In your [Google Account Security panel](https://myaccount.google.com/security), ensure **2-Step Verification** is enabled.
2. Open the [App Passwords panel](https://myaccount.google.com/apppasswords) and generate an app password named `Forgejo Appliance`.
3. Copy the 16-character password (without spaces) into `PASSWD` in [`forgejo-appliance.yml`](./forgejo-appliance.yml).

### Build the Appliance: `build-appliance.sh`

Provision the VM, restore any existing backups/state, and start Forgejo, PostgreSQL, and `tsbridge`:

```zsh
./build-appliance.sh
```

### Tear Down the Appliance: `teardown-appliance.sh`

* **Standard teardown (preserves local backups, Tailscale identity, and TLS certificates):**
  ```zsh
  ./teardown-appliance.sh
  ```
* **Full purge (preserves local backups, evicts the node from Tailscale, and clears saved Tailscale/TLS credentials from Keychain):**
  ```zsh
  ./teardown-appliance.sh --purge
  ```

### Configure Google Social Auth

Perform this once after the initial build (the encrypted OAuth2 source is stored in PostgreSQL and survives future rebuilds):

1. **Create OAuth Credentials in Google Cloud Console:**
   * Sign into the [Google Cloud Console](https://console.cloud.google.com/) with your **Google Workspace administrator account** (verify the top-right avatar is not a personal `@gmail.com` account).
   * Click **Select a project → New Project**, name it (e.g., `forgejo-appliance`), leave your Workspace organization as the parent resource, click **Create**, and select the new project.
   * Open **Google Auth Platform** (via the search bar or **☰ → APIs & Services → OAuth consent screen**) and click **Get Started**:
     * **App Information:** Enter an app name (e.g., `Forgejo Appliance`) and select your Workspace admin email as the support email.
     * **Audience:** Select **External**.
     * **Contact Information:** Enter your Workspace admin email, accept the *User Data Policy*, and click **Create**.
   * In the **Google Auth Platform** sidebar, click **Audience**:
     * Keep **Publishing status** set to **Testing** *(do not click Publish app)*.
     * Under **Test users**, click **+ Add users**, add the Google email addresses (all lowercase) of every allowed user (up to 100), and click **Save**.
   * In the **Google Auth Platform** sidebar, click **Clients → + Create client**:
     * **Application type:** `Web application`
     * **Name:** `Forgejo Appliance`
     * **Authorized JavaScript origins:** *(leave blank)*
     * **Authorized redirect URIs:** Click **+ Add URI** and add (case-sensitive):
       ```text
       https://YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN/user/oauth2/Google/callback
       ```
     * Click **Create**, copy the **Client ID** and **Client secret** using the Console copy buttons (or downloaded JSON), and store the JSON file in your password manager (outside Git).

2. **Add the Authentication Source in Forgejo:**
   * Sign into `https://YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN/` as `forgejo-admin`.
   * Navigate to **Site Administration → Identity & Access → Authentication Sources → Add Authentication Source**.
   * Fill in:
     * **Authentication Type:** `OAuth2`
     * **Authentication Name:** `Google` *(case-sensitive; must match `/user/oauth2/Google/callback`)*
     * **OAuth2 Provider:** `Google`
     * **Client ID (Key):** *Paste your Google Client ID*
     * **Client Secret:** *Paste your Google Client Secret*
     * **This authentication source is activated**: *Keep checked*
   * Click **Add Authentication Source**.

3. **Verify Sign-In and Rebuild Persistence:**
   * On a separate device connected to your tailnet, visit `https://YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN/user/login`, confirm no local **Register** button is shown, and click **Sign in with Google** using an *authorized Test User* Google account.
   * Run [`./test-appliance.sh`](./test-appliance.sh) (see [Verify the Deployment: `test-appliance.sh`](#verify-the-deployment-test-appliancesh)), then sign out and sign in again with Google Social Auth to confirm that the new OAuth2 configuration survives rebuilds.

### Maintenance Procedures

Because the OrbStack VM is treated as immutable infrastructure, software updates replace the VM rather than patching it in place:

1. Run [`./teardown-appliance.sh`](./teardown-appliance.sh) to extract a local backup and remove the VM.
2. Update the version variables in [`config.env`](./config.env):
   * `UBUNTU_SERVER`
   * `POSTGRES_VERSION`
   * `FORGEJO_VERSION`
   * `TSBRIDGE_VERSION`
3. Run [`./build-appliance.sh`](./build-appliance.sh) to build a new VM and restore your local backup.

---

## Onboarding Guide

### Admin Steps

1. **Invite the user to your tailnet:**
   * Open the [Tailscale Admin Console](https://login.tailscale.com/admin) and navigate to **Users → Invite users**.
   * If **Device Approval** is enabled, approve the user's device after they sign in.
2. **Authorize the user's Google email in Google Cloud:**
   * Open your project in the [Google Cloud Console](https://console.cloud.google.com/) and navigate to **Google Auth Platform → Audience → Test users**.
   * Click **+ Add users**, enter the user's Google email address in all lowercase (`@gmail.com` or Google Workspace), and click **Save**.
3. **Share the Forgejo URL:**
   * Send the user `https://YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN/`.

### New User Steps

1. **Join the tailnet:**
   * Install the Tailscale app, sign in, accept the invite, and confirm Tailscale is connected.
2. **Sign into Forgejo with Google:**
   * Visit `https://YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN/` and click **Sign in with Google** with your authorized Google account. On your first login, Forgejo prompts you once to choose your preferred Forgejo username and links it to your Google account.
3. **Generate an Application Token for Git CLI (HTTPS):**
   * Click your avatar (top-right) → **Settings → Applications**.
   * Under **Manage Access Tokens**, enter a descriptive **Token Name** (e.g., `MacBook Pro`).
   * Under **Repository and organization access**, select **All (public, private and limited)** so private repositories are included *(required; left unselected by default)*.
   * Expand **Select permissions**, set **repository** to **Read and write** (leave all other permissions at **No access**), and click **Generate Token**.
   * Copy the generated token immediately *(Forgejo displays it only once)* and paste it as the password (with your Forgejo **username**) when Git prompts for credentials on your first HTTPS `git clone` or `git push`.

---

## Git Example

All git operations use HTTPS authentication. To push an existing local repository to your Forgejo appliance:

1. **Create an application token:** Sign into your Forgejo account in a browser (`https://YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN/`), click your avatar (top-right) → **Settings → Applications**, generate a token with repository read and write permissions, and copy it.
2. **Add the Forgejo remote:**
   ```zsh
   git remote add origin https://YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN/YOUR_FORGEJO_USERNAME/YOUR_REPO.git
   ```
3. **Push your branch:**
   ```zsh
   git push --set-upstream origin main
   ```
4. **Authenticate when prompted:** Enter your Forgejo **username** and paste your **application token** as the password *(your system credential helper will cache it for future commands)*.

---

## Backup Guide (optional)

For an overview of how local backups and offsite Borg backups fit together, see [Local Backups vs. Remote Borg Backups](#local-backups-vs-remote-borg-backups).

### Install [BorgBackup](https://borgbackup.readthedocs.io/)

```zsh
brew install borgbackup
borg --version
```

### Register Your Borg Repo with Your rsync.net Account

1. **Configure `BORG_REPO` and `BORG_REMOTE_PATH` in [`config.env`](./config.env):**
   Replace `YOUR_RSYNCNET_ACCOUNT` with your rsync.net account identifier (leave `BORG_REMOTE_PATH` empty for non-rsync.net SSH servers):
   ```zsh
   BORG_REPO="YOUR_RSYNCNET_ACCOUNT@YOUR_RSYNCNET_ACCOUNT.rsync.net:forgejo-appliance-backup"
   BORG_REMOTE_PATH="borg14"
   ```

2. **Configure SSH Key Access:**
   Upload your public key with `scp`:
   ```zsh
   scp ~/.ssh/id_ed25519.pub YOUR_RSYNCNET_ACCOUNT@YOUR_RSYNCNET_ACCOUNT.rsync.net:.ssh/authorized_keys
   ```
   NB: `scp` will overwrite `.ssh/authorized_keys`. So if the existing file contains other keys, you should download it first, append your new key locally, and then `scp` the updated file.

   If using a non-default key filename, add a `Host` entry to `~/.ssh/config`:
   ```sshconfig
   Host YOUR_RSYNCNET_ACCOUNT.rsync.net
       User YOUR_RSYNCNET_ACCOUNT
       IdentityFile ~/.ssh/id_custom_ed25519
       IdentitiesOnly yes
   ```

   Verify passwordless access and the remote Borg version:
   ```zsh
   ssh YOUR_RSYNCNET_ACCOUNT@YOUR_RSYNCNET_ACCOUNT.rsync.net borg14 --version
   ```

3. **Store Borg Passphrase in Apple Keychain:**
   Generate a strong passphrase (e.g., `openssl rand -base64 24`), save a copy in your password manager, and store it in Apple Keychain:
   ```zsh
   ./store-borg-passphrase.sh
   ```

4. **Initialize the Remote Borg Backup Repo:**
   Initialize the repository once using the Keychain passphrase:
   ```zsh
   BORG_PASSCOMMAND="security find-generic-password -s forgejo-appliance-borg-passphrase -w" \
     borg init --remote-path=borg14 -e repokey YOUR_RSYNCNET_ACCOUNT@YOUR_RSYNCNET_ACCOUNT.rsync.net:forgejo-appliance-backup
   ```

   Export a paper backup of the repository key and store it alongside your passphrase (both are required for disaster recovery):
   ```zsh
   borg key export --remote-path=borg14 --paper YOUR_RSYNCNET_ACCOUNT@YOUR_RSYNCNET_ACCOUNT.rsync.net:forgejo-appliance-backup
   ```

### Configuring the Retention Policy

Adjust the retention settings in [`config.env`](./config.env):

```zsh
# granular retention policy (defaults: 7 daily, 4 weekly, 6 monthly)
BORG_KEEP_DAILY=7
BORG_KEEP_WEEKLY=4
BORG_KEEP_MONTHLY=6
BORG_KEEP_YEARLY=""

# or specify a raw override to pass custom flags directly to 'borg prune':
# BORG_RETENTION_POLICY="--keep-within=14d --keep-monthly=12"
```

When `BORG_RETENTION_POLICY` is set, it overrides the individual `BORG_KEEP_*` values.

### Backup Workflow

> **Note:** When the OrbStack VM is running, [`borg-backup.sh`](./borg-backup.sh) automatically extracts a fresh, consistent `./forgejo-backup.tar` and `./forgejo-db.sql` from the appliance (briefly stopping and restarting `forgejo` while leaving `tsbridge` up) before uploading to Borg. If the VM is stopped—or if you pass `--skip-extract`—it uploads the existing host bundles instead.

#### Manual Backups

Extract a fresh snapshot from the running appliance (or use existing local bundles if stopped), upload to Borg, and prune old archives:

```zsh
./borg-backup.sh
```

#### Automatic Backups

To run [`borg-backup.sh`](./borg-backup.sh) automatically every night at 02:00:

1. **Create `~/Library/LaunchAgents/com.forgejo-appliance.backup.plist`** with the absolute path to `borg-backup.sh`:

   ```xml
   <?xml version="1.0" encoding="UTF-8"?>
   <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
   <plist version="1.0">
   <dict>
       <key>Label</key>
       <string>com.forgejo-appliance.backup</string>

       <key>ProgramArguments</key>
       <array>
           <!-- Replace with the absolute path on your macOS host: -->
           <string>/Users/YOUR_MAC_USERNAME/PATH_TO_REPO/borg-backup.sh</string>
       </array>

       <key>EnvironmentVariables</key>
       <dict>
           <!-- Include Homebrew's bin directory so launchd can locate borg -->
           <key>PATH</key>
           <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
       </dict>

       <key>StartCalendarInterval</key>
       <dict>
           <key>Hour</key>
           <integer>2</integer>
           <key>Minute</key>
           <integer>0</integer>
       </dict>

       <key>StandardOutPath</key>
       <string>/tmp/forgejo-backup.log</string>
       <key>StandardErrorPath</key>
       <string>/tmp/forgejo-backup.err</string>
   </dict>
   </plist>
   ```

2. **Load the Launch Agent:**
   ```zsh
   launchctl load ~/Library/LaunchAgents/com.forgejo-appliance.backup.plist
   ```

### Using Borg Backups

#### Listing

List available remote snapshots along with original, compressed and unique (deduplicated) sizes and the repository total on disk:

```zsh
./list-borg-backups.sh
```

Inspect a single snapshot's per-file sizes and chunk counts (or filter/format with Borg options such as `--last 5` or `--iec`):

```zsh
./list-borg-backups.sh 2026-12-09
```

#### Restoring

##### Do You Need a Borg Restore, or Is Git Sufficient?

Borg backs up the **Forgejo server's state** inside the VM (bare Git repositories and attachments in `forgejo-backup.tar`, plus PostgreSQL metadata in `forgejo-db.sql`)—not local working copies on your Mac.

* **Use Git instead of Borg** if you accidentally modified, deleted, or committed unwanted changes in a local working directory (use `git restore <file>`, `git revert <commit>`, or `git reset --hard <commit>`). Even after an accidental push, Git history normally lets you recover cleanly without rolling back the entire server.
* **Use a Borg restore** when you need to recover **server-side state** that Git alone cannot restore—such as a deleted Forgejo repository, lost database metadata (issues, pull requests, comments, accounts, webhooks), a destructive force-push, or disaster recovery onto a replacement Mac.

##### What `borg-restore.sh` Actually Does

Unlike [`borg-backup.sh`](./borg-backup.sh), [`borg-restore.sh`](./borg-restore.sh) is intentionally **host-side only** so running it cannot accidentally overwrite a live Forgejo server:

* It extracts `forgejo-backup.tar` and `forgejo-db.sql` from the specified remote Borg archive into a staging directory, verifies both files, backs up any existing host bundles as `*.bak`, and copies the restored bundles into the repo directory on your macOS host.
* It does **not** modify the running VM, and it does **not** touch tracked files in your local Git checkouts.

##### Full Appliance Restore Procedure

> **Important:** If the appliance VM is currently running, run `./teardown-appliance.sh` **before** `./borg-restore.sh`. Running `./teardown-appliance.sh` *after* `./borg-restore.sh` will overwrite your freshly restored host bundles with the current VM's state.

1. **Tear down the running VM** *(skip this step if recovering on a fresh Mac with no VM)*:
   ```zsh
   ./teardown-appliance.sh
   ```
   *(Preserves your Tailscale identity and TLS certificates in Apple Keychain and removes the existing VM.)*

2. **Restore the desired snapshot onto the macOS host:**
   ```zsh
   ./list-borg-backups.sh
   ./borg-restore.sh <archive_name>
   # example:
   ./borg-restore.sh 2026-12-06
   ```

3. **Rebuild the appliance to load the restored data into a fresh VM:**
   ```zsh
   ./build-appliance.sh
   ```
   *(Loads `./forgejo-backup.tar` into `/var/lib/forgejo` and `./forgejo-db.sql` into PostgreSQL before starting Forgejo and `tsbridge`.)*

4. **Sync local Git working copies *(if needed)*:**
   Restoring the appliance rolls back the remote repositories hosted on Forgejo, not your local working trees. Verify the restored state in the Forgejo web UI, clone into a fresh directory, or resync an existing checkout with `git fetch origin` (and `git reset --hard origin/<branch>` if you want to discard newer local commits).

---

## Testing Guide

### Verify the Deployment: `test-appliance.sh`

Run the automated multi-cycle teardown/rebuild verification suite:

```zsh
./test-appliance.sh
```

### Send a Test Email to Verify the SMTP Configuration

```zsh
./test-smtp.sh
```

### Verify Backups

Run the non-destructive end-to-end backup, listing, and restore verification test:

```zsh
./test-borg-backup.sh
```

### Connecting to an OrbStack VM

OrbStack lets you connect directly from a macOS host to a guest VM without needing SSH. Because `[mirrored-user]` is the default account for OrbStack integration, the `orb` command can be used from your Mac without needing to specify a user flag. Conversely, OrbStack's `mac` interoperability command allows you to execute commands on the macOS host from inside the VM. These commands run natively as the macOS host user running the OrbStack app and their standard output is also mapped to the Ubuntu shell.

```zsh
# connect with an interactive shell as [mirrored-user] (default)
orb -m forgejo-appliance

# connect with an interactive shell as forgejo
orb -m forgejo-appliance -u forgejo

# check the health of a specific systemd service
orb exec -m forgejo-appliance systemctl status tsbridge

# inspect recent service logs using passwordless sudo
orb exec -m forgejo-appliance sudo journalctl -u tsbridge.service -n 50 --no-pager
```

### DNS Workaround

While iteratively developing and testing a VM image, it's possible to lose connection with the image even though you can ping its IP address, the node appears in `login.tailscale.com/machines` and `orb exec -m forgejo-appliance systemctl status tsbridge` looks good. The problem is often with the macOS host's MagicDNS service. The workaround is to toggle the Tailscale service on the macOS menu bar on and off.

On the macOS side, you can flush the DNS cache:

```zsh
sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder
```

### Stacked Tailscale Nodes

It's possible to get Tailscale into a state where it creates multiple nodes with similar names: `mynode`, `mynode-1`, `mynode-2`, ...visible on `login.tailscale.com/machines`. This leads to incorrect IP address errors.

The solution is to flush the system completely:

1. delete all of the related Tailscale nodes
2. stop and restart the Tailscale daemon on the macOS host
3. `./teardown-appliance.sh --purge`

---

## Implementation Notes

### Architecture

```text
┌───────────────────────────────────┐   ┌─────────────────────────────┐
│ Tailscale clients                 │   │ Google services             │
│ (browser + git over HTTPS)        │   │ (OAuth2 login + Gmail SMTP) │
└──┬────────────────────────────────┘   └─────────────────────────────┘
   │                                       ▲
   │ Tailscale HTTPS                       │ outbound HTTPS / SMTP
   │ (Let's Encrypt TLS via MagicDNS)      │ (web login
   │                                       │  + notifications)
   ▼                                       │
┌──────────────────────────────────────────┴──────────────────────────┐
│ host Mac (macOS / Apple Silicon)                                    │
│ ┌─────────────────────────────────────────────────────────────────┐ │
│ │ OrbStack VM: forgejo-appliance                                  │ │
│ │ (Ubuntu 26.04 ARM64, HTTPS only)                                │ │
│ │ ┌───────────┐                ┌───────────┐             ┌──────┐ │ │
│ │ │ Tailscale │  UNIX socket   │  Forgejo  │ UNIX socket │ PG18 │ │ │
│ │ │           │ ─────────────► │           │ ──────────► │      │ │ │
│ │ │ tsbridge  │ /run/forgejo/  │ git repos │ /var/run/   │  DB  │ │ │
│ │ │ TLS proxy │ forgejo.sock   │           │ postgresql  │      │ │ │
│ │ └───────────┘                └───────────┘             └──────┘ │ │
│ └────────────────────────────────────┬────────────────────────────┘ │
│                                      │                              │
│                                  orb exec                           │
│                    (build / teardown / backup / restore)            │
│                   ┌──────────────────┴──────────────────┐           │
│                   ▼                                     ▼           │
│ ┌───────────────────────────────────┐  ┌──────────────────────────┐ │
│ │ Apple Keychain                    │  │ local backup files       │ │
│ │ • TS OAuth client secret          │  │ • forgejo-backup.tar     │ │
│ │ • TS WireGuard & TLS credentials  │  │ • forgejo-db.sql         │ │
│ │ • Forgejo admin password          │  └────────────┬─────────────┘ │
│ │ • Forgejo SECRET_KEY              │               │               │
│ │ • Borg repo passphrase            │               │ BorgBackup    │
│ └───────────────────────────────────┘               │ (optional)    │
└─────────────────────────────────────────────────────┼───────────────┘
                                                      │
                                                      │ SSH
                                                      ▼
                                        ┌─────────────────────────────┐
                                        │ offsite storage (rsync.net) │
                                        │ encrypted Borg repo         │
                                        └─────────────────────────────┘
```

* **Zero external TCP exposure:** All user traffic enters over Tailscale HTTPS terminated by `tsbridge` with automatic Let's Encrypt TLS certificates, then travels strictly over local UNIX domain sockets inside the VM (`tsbridge` → Forgejo → PostgreSQL).
* **Disposable VM, persistent host state:** The OrbStack VM is treated as immutable infrastructure. Long-lived secrets and Tailscale/TLS identity live in Apple Keychain; repositories and relational metadata are extracted to local host backups (`forgejo-backup.tar` and `forgejo-db.sql`) on teardown and optionally replicated offsite with BorgBackup.

#### Why an OrbStack VM Instead of a Container?

* **`systemd` + `cloud-init` orchestration:** An OrbStack VM natively supports `systemd` and `cloud-init`, whereas running `systemd` in an OCI container requires workarounds. Running PostgreSQL, Forgejo and `tsbridge` inside one lightweight Ubuntu VM lets `systemd` manage service ordering, logs and local UNIX sockets—without multi-container Compose stacks, cross-container socket bind-mounts or UID/GID permission juggling.
* **Bidirectional macOS & Apple Keychain integration:** This blueprint relies heavily on OrbStack's integration with Apple Keychain for native secrets storage. While an OCI container supports **host-initiated** secret injection (macOS scripts pushing secrets in or pulling state out), an OrbStack VM provides full **two-way** host integration: host scripts manage lifecycle secrets via `orb exec`, and processes inside the Linux guest can also read and write data in Apple Keychain via OrbStack's `mac` bridge when needed.

#### Local Backups vs. Remote Borg Backups

This appliance separates local lifecycle persistence from offsite disaster recovery:

* **Local Backups ([`teardown-appliance.sh`](./teardown-appliance.sh) and [`build-appliance.sh`](./build-appliance.sh)):**
  Because the OrbStack VM is treated as immutable infrastructure—destroyed and rebuilt from scratch rather than patched in place—we do not snapshot the entire VM disk. Instead, [`teardown-appliance.sh`](./teardown-appliance.sh) extracts the server's state into two complementary files on your macOS host, which [`build-appliance.sh`](./build-appliance.sh) restores into the fresh VM:
  - **User Accounts and Metadata (`forgejo-db.sql`):** The relational database stores user accounts, authentication sources, organization memberships, repository ownership and permissions, issues, pull requests, comments, reviews, webhooks and application tokens. Without this database, Forgejo has no user accounts, permissions or project management data.
  - **Git Repositories (`forgejo-backup.tar`):** The uncompressed, deterministically sorted filesystem archive (`tar --sort=name`) from `/var/lib/forgejo` stores the actual Git repositories (bare `.git` directories containing commits, branches and trees), along with user avatars, release attachments and Git LFS objects. Leaving the tarball uncompressed allows Borg to deduplicate unchanged blocks before applying compression (`auto,zstd`).
  - **Tailscale Identity, TLS Certs & Forgejo `SECRET_KEY`:** Encrypted and cached in Apple Keychain to preserve the node's WireGuard keys, Let's Encrypt certificates and Forgejo's database encryption key (`SECRET_KEY`, injected into `/etc/forgejo/app.ini`) across rebuilds.

  Together, `forgejo-db.sql` (metadata like PRs and issues) and `forgejo-backup.tar` (git repositories) form the complete state of the server. Because these are logical exports (SQL statements and a tar archive) rather than raw disk blocks, they can restore cleanly, even across OS updates and PostgreSQL version upgrades.

* **Optional Remote Borg Backups ([`borg-backup.sh`](./borg-backup.sh) and [`borg-restore.sh`](./borg-restore.sh)):**
  For automated, encrypted remote disaster recovery, we provide an **optional** [BorgBackup](https://borgbackup.readthedocs.io/) strategy targeting [rsync.net](https://www.rsync.net/). When the VM is running, [`borg-backup.sh`](./borg-backup.sh) extracts a fresh local backup bundle (`forgejo-backup.tar` and `forgejo-db.sql`) automatically (falling back to existing host bundles if the VM is stopped), creates client-side encrypted, block-deduplicated, `zstd`-compressed Borg snapshots in a remote repository (`borg create` + `borg prune`), and [`borg-restore.sh`](./borg-restore.sh) restores from them when needed (staging and verifying in a temporary directory before replacing host files).

  Borg provides client-side encryption and block-level deduplication, which is efficient for daily database dumps and repository tarballs since Borg only uploads the bytes that changed.

### Files

#### Provisioning & Lifecycle

| File | Description |
| :--- | :--- |
| `README.md` | This file. |
| `LICENSE` | [2-clause BSD license.](https://opensource.org/license/bsd-2-clause) |
| `config.env` | Configuration variables (`FORGEJO_VM`, software versions, Tailscale settings, Forgejo admin email, Keychain item keys and optional Borg backup settings). |
| `forgejo-appliance.yml` | `cloud-init` YAML file that provisions packages, the `forgejo` service user, `app.ini`, `pg_hba.conf`, `tsbridge.toml` and `systemd` service units. |
| `build-appliance.sh` | Provisions the VM, injects Tailscale/TLS credentials and the persistent Forgejo `SECRET_KEY` from Keychain, restores local backups, starts system services and ensures the `forgejo-admin` account exists. |
| `teardown-appliance.sh` | Halts services, extracts a local backup and saves `tsbridge` WireGuard/TLS credentials in Apple Keychain, then destroys the VM instance. Includes a `--purge` flag for Tailscale node eviction. |
| `store-ts-oauth-client-secret.sh` | Prompts for and securely stores the Tailscale OAuth Client Secret into the macOS host's Apple Keychain. |
| `store-forgejo-admin-password.sh` | Prompts for and securely stores the `forgejo-admin` administrator password into the macOS host's Apple Keychain. |
| `test-appliance.sh` | Automates a multi-cycle lifecycle stress test to validate infrastructure resilience, network convergence and database persistence. |
| `test-smtp.sh` | Sends a test notification email via Forgejo to verify the Google SMTP configuration. |
| `utils.sh` | Shared `zsh` logging helpers, Borg prerequisites validator, live VM backup extraction helper and a local-terminal check that prevents Keychain-dependent scripts from running over SSH. |

#### Backup & Restore (Optional)

| File | Description |
| :--- | :--- |
| `borg-backup.sh` | Extracts a fresh `forgejo-backup.tar` and `forgejo-db.sql` from the running VM (or reuses existing host files when stopped / with `--skip-extract`), uploads a deduplicated `zstd`-compressed snapshot to the Borg repository and prunes old archives. |
| `borg-restore.sh` | Extracts `forgejo-backup.tar` and `forgejo-db.sql` from a specified Borg archive onto the macOS host (host-side only; does not modify the running VM). |
| `store-borg-passphrase.sh` | Prompts for and securely stores the Borg backup repo passphrase into the macOS host's Apple Keychain. |
| `list-borg-backups.sh` | Lists available snapshot archives with original, compressed and deduplicated sizes plus the repository total on disk (or per-file sizes and chunk counts when given an archive name). |
| `test-borg-backup.sh` | Automates end-to-end verification of the Borg backup, listing and restoration pipeline using a checksum-verified test bundle. |

#### Local Backup Files

The following table describes the local backup files generated by `borg-backup.sh` and `teardown-appliance.sh`.

| File | Description |
| :--- | :--- |
| `forgejo-backup.tar` | Uncompressed, deterministically sorted tarball of `/var/lib/forgejo` containing the bare Git repositories, user avatars, release attachments and Git LFS objects (left uncompressed so Borg can deduplicate unchanged blocks before compressing). |
| `forgejo-db.sql` | SQL dump containing user accounts, authentication sources, repository metadata, issues, pull requests, comments, webhooks and application tokens. |

### Tech Stack

This blueprint relies on a specific set of deployment options chosen for lightweight performance, deep macOS integration and hands-off maintenance:

| Component | Description |
| :--- | :--- |
| **OrbStack** | A lightweight VM/container runtime with native macOS networking and filesystem integration. |
| **`cloud-init`** | Declaratively provisions packages, system users, configuration files (`app.ini`, `tsbridge.toml`) and `systemd` service units. |
| **Ubuntu Server (Cloud Image)** | Provides a minimal Linux system environment with `cloud-init` pre-installed (provisioned automatically by OrbStack via `ubuntu:26.04`). |
| **`systemd`** | Orchestrates service lifecycles and UNIX socket dependencies between Forgejo, PostgreSQL and `tsbridge`. |
| **UNIX Domain Sockets** | Provides zero-network-exposure inter-process communication inside the VM (`/run/forgejo/forgejo.sock` and `/var/run/postgresql/.s.PGSQL.5432`). |
| **Forgejo** | A lightweight, self-hosted Git service written in Go. Runs over a local UNIX socket (`/run/forgejo/forgejo.sock`) without exposing TCP ports. |
| **PostgreSQL** | A relational database server configured with local UNIX socket trust authentication. While Forgejo includes SQLite in its binary, PostgreSQL can handle concurrent writes, making it a safer and more performant choice for a small to medium-sized server at the footprint cost of about ~150 MB storage and ~100 MB RAM. |
| **Tailscale** | An open source mesh VPN based on WireGuard. Internally, this appliance uses `tsbridge`, a Tailscale-aware reverse proxy that maps the Tailnet HTTPS ingress layer directly to Forgejo's local UNIX socket. |
| **Let's Encrypt** | Automatically provisions publicly trusted ACME TLS certificates for the internal Tailscale MagicDNS domain via `tsbridge` without exposing ports 80 or 443. |
| **Apple Keychain** | Native macOS secrets management. |
| **`zsh`** | Powers the host-side lifecycle, provisioning, testing and backup orchestration scripts on macOS. Chosen because `zsh` is macOS's default shell—fitting this blueprint's Apple-centric design—though note that Ubuntu Server does not install `zsh` by default inside the VM. |
| **`launchd`** | Native macOS service manager used to schedule automated nightly runs of [`borg-backup.sh`](./borg-backup.sh). |
| **Google OAuth2 (Social Auth)** | Authenticates authorized end users into the Forgejo web UI via Google Cloud's free OAuth **Test users** list without local password self-registration. |
| **Google SMTP** | Maps a Google Workspace email alias to Forgejo for reliable, authenticated outbound system notifications. |
| **BorgBackup / rsync.net** | Provides optional client-side encrypted, block-deduplicated offsite backups of the database dump and repository archive over SSH. |

#### Why PostgreSQL instead of SQLite?

While SQLite is incredibly fast and compiled directly into the Forgejo binary (requiring zero setup), it relies on file-level locking for database writes. If two users push code concurrently, or a user pushes code while a background worker is updating an issue tracker, SQLite can throw database is locked errors.

PostgreSQL uses Multi-Version Concurrency Control (MVCC) and row-level locking. For a database server expected to handle concurrent git operations and CI/CD API polling, PostgreSQL provides guaranteed transactional stability without sacrificing data integrity. The extra footprint (~100 MB RAM) is a reasonable price to pay for the added reliability.

#### Why `tsbridge` instead of `tailscaled` + a Reverse Proxy?

Exposing a web service on a Tailnet normally requires installing the full `tailscaled` daemon plus either imperative `tailscale serve` rules or a separate reverse proxy (Caddy or Nginx) with TLS configuration. `tsbridge` collapses that entire ingress layer into a single lightweight Go binary built on Tailscale's userspace `tsnet` library:

* **Declarative configuration:** Rather than running imperative `tailscale serve` CLI commands that mutate daemon state, routing is declared in a short `/etc/tsbridge/tsbridge.toml` file baked directly into [`forgejo-appliance.yml`](./forgejo-appliance.yml)—a clean fit for an immutable, `cloud-init`-provisioned VM.
* **Native UNIX socket & automatic TLS:** `tsbridge` terminates Tailscale HTTPS (`:443`) with automatic Let's Encrypt certificates and proxies directly to `unix:///run/forgejo/forgejo.sock`, keeping internal traffic off TCP entirely without needing Caddy, Nginx or `tailscaled`.
* **First-class OAuth & compact state:** `tsbridge` authenticates directly via Tailscale OAuth client credentials and keeps its entire runtime identity and TLS cache inside `/var/lib/tsbridge`, small enough for [`teardown-appliance.sh`](./teardown-appliance.sh) and [`build-appliance.sh`](./build-appliance.sh) to cache in Apple Keychain across rebuilds.
* **Intentional tradeoff:** `tsbridge` is strictly an HTTP/HTTPS proxy and does not forward raw TCP or SSH—which aligns with this appliance's HTTPS-only Git model (appliances that require SSH access, such as a build server, use `tailscaled` with Tailscale SSH instead).

### Secrets Management with Apple Keychain

The lifecycle scripts save and restore secrets between the VM and Apple Keychain across rebuilds. The following table describes five Keychain items managed by the appliance:

| Item | Variable | Type | Size (Bytes) | Description |
| :--- | :--- | :--- | :--- | :--- |
| `forgejo-appliance-ts-oauth-secret` | `TS_OAUTH_SECRET_KEY` | Operator-Managed | ~50–70 | Tailscale OAuth client secret used by `tsbridge` to authenticate the appliance to your tailnet (stored via [`store-ts-oauth-client-secret.sh`](./store-ts-oauth-client-secret.sh)). |
| `forgejo-admin-password` | `FORGEJO_ADMIN_PASSWORD_KEY` | Operator-Managed | ~12–64 | Administrator password used by [`build-appliance.sh`](./build-appliance.sh) to create the `forgejo-admin` user on first boot (stored via [`store-forgejo-admin-password.sh`](./store-forgejo-admin-password.sh)). |
| `forgejo-appliance-borg-passphrase` | `BORG_PASSPHRASE_KEY` | Operator-Managed | ~20–64 | Passphrase used by Borg to encrypt and decrypt offsite backup snapshots on rsync.net (stored via [`store-borg-passphrase.sh`](./store-borg-passphrase.sh)). |
| `forgejo-appliance-secret-key` | `FORGEJO_SECRET_KEY` | Appliance-Managed | 64 | Persistent Forgejo `SECRET_KEY` injected into `/etc/forgejo/app.ini` so encrypted database fields (OAuth2 client secrets, 2FA secrets, webhooks) remain readable across VM rebuilds. |
| `forgejo-appliance-ts-state-cache` | `TS_STATE_CACHE` | Appliance-Managed | ~90 | Runtime Tailscale/TLS credentials from `/var/lib/tsbridge`: bundles the **WireGuard node private key** (prevents MagicDNS collisions) and the **ACME TLS certificate & key** (avoids Let's Encrypt rate limits). |

#### Why Store Runtime Cryptography in Keychain?

* **Zero Filesystem Exposure:** Because `/var/lib/tsbridge` contains unencrypted private keys, writing them to the host filesystem as loose files would risk accidental commits to Git. Storing them encrypted at rest in Apple Keychain keeps private keys off the host disk entirely.
* **Efficiency:** [`teardown-appliance.sh`](./teardown-appliance.sh) tar-compresses and base64-encodes these credentials into a tiny ~90-byte payload. [`build-appliance.sh`](./build-appliance.sh) then decodes it back into the fresh VM in milliseconds.
* **Lifecycle Purge:** When you want a clean slate, running [`./teardown-appliance.sh --purge`](./teardown-appliance.sh) evicts the machine from Tailscale and deletes `forgejo-appliance-ts-state-cache` automatically (while preserving your operator-managed secrets and `forgejo-appliance-secret-key` so database backups remain decryptable).

#### Backing Up Static Secrets to iCloud via Apple Passwords

Because `/usr/bin/security` writes to the local file-based Login Keychain (`~/Library/Keychains/login.keychain-db`), these items are backed up by Time Machine but are **not** synced to iCloud. Apple's iCloud Keychain (the Data Protection keychain behind the **Passwords** app) requires a code-signed app bundle with Keychain entitlements, so terminal scripts cannot write to it directly.

For disaster recovery onto a replacement Mac, save a one-time iCloud-synced copy of your static secrets in the **Apple Passwords** app. Together, the appliance relies on the following static secrets:

| Secret | Where it lives on this Mac | Apple Passwords entry |
| :--- | :--- | :--- |
| `forgejo-admin-password` | Login Keychain | Forgejo Appliance (Password) |
| `forgejo-appliance-secret-key` | Login Keychain | Forgejo Appliance (Notes) |
| Google OAuth Client ID & Client Secret | Google Cloud Console / `client_secret.json` / Forgejo DB | Forgejo Appliance (Notes) |
| Google SMTP App Password | [`forgejo-appliance.yml`](./forgejo-appliance.yml) (`[mailer] PASSWD`) | Forgejo Appliance (Notes) |
| `forgejo-appliance-borg-passphrase` *(optional)* | Login Keychain | Borg / rsync.net (Password) |
| rsync.net account credentials *(optional)* | rsync.net account login / `~/.ssh` key | Borg / rsync.net (User Name / Notes) |
| Borg paper key *(optional)* | Output of `borg key export --paper` | Borg / rsync.net (Notes) |

1. **Print the three static secrets stored in your local Login Keychain** (run in a local macOS terminal):
   ```zsh
   security find-generic-password -s forgejo-admin-password -w
   security find-generic-password -s forgejo-appliance-secret-key -w
   security find-generic-password -s forgejo-appliance-borg-passphrase -w  # if using Borg
   ```

2. **Create a Forgejo Appliance entry in Apple Passwords:**
   * Open the **Passwords** app and click **+** (New Password).
   * **Website:** `https://YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN`
   * **User Name:** `forgejo-admin`
   * **Password:** paste the `forgejo-admin-password` value.
   * **Notes:** paste your `forgejo-appliance-secret-key`, Google OAuth Client ID & Client Secret, and Google SMTP App Password.
   * Click **Save**.

3. **Create a Borg / rsync.net entry in Apple Passwords *(optional, if using remote backups)*:**
   * Click **+** (New Password).
   * **Website:** `YOUR_RSYNCNET_ACCOUNT.rsync.net`
   * **User Name:** `YOUR_RSYNCNET_ACCOUNT`
   * **Password:** paste the `forgejo-appliance-borg-passphrase` value.
   * **Notes:** paste your rsync.net account login/credentials (needed to authorize a new SSH key from a replacement Mac) and the output of:
     ```zsh
     borg key export --remote-path=borg14 --paper YOUR_RSYNCNET_ACCOUNT@YOUR_RSYNCNET_ACCOUNT.rsync.net:forgejo-appliance-backup
     ```
     *(Both the key and passphrase are required to decrypt your Borg repo if the remote `repokey` copy is ever lost.)*
   * Click **Save**.

*(You do not need to back up `forgejo-appliance-ts-state-cache`, which is disposable, or `forgejo-appliance-ts-oauth-secret`, which can be regenerated anytime in the Tailscale Admin Console.)*

If you ever rebuild on a new Mac, re-populate the local Login Keychain using the `store-*.sh` scripts plus:
```zsh
security add-generic-password -a "$USER" -s forgejo-appliance-secret-key -w "<SECRET_KEY>" -U
```
before restoring your Borg backup and running [`./build-appliance.sh`](./build-appliance.sh).

### Accounts and Privilege Separation

The appliance isolates privileges across three distinct layers—**Linux**, **PostgreSQL** and **Forgejo**:

| Account | Layer | Description |
| :--- | :--- | :--- |
| `*[mirrored-user]*` | Linux | The privileged OrbStack hypervisor management account. OrbStack automatically provisions a Linux account matching the host macOS username and grants it passwordless `sudo` to facilitate host-to-guest automation. It acts as the default context for all `orb` commands. |
| `root` | Linux | The privileged top-level Linux administrative account. It runs the `tsbridge` service and is required for system-level backup and restore operations. |
| `forgejo` | Linux, PostgreSQL | The unprivileged application service account and database owner. In Linux, it runs the Forgejo daemon (`/home/forgejo/bin/forgejo`) and owns `/var/lib/forgejo`. In PostgreSQL, it is the role that owns the `forgejo` database and authenticates over the local UNIX socket. |
| `postgres` | Linux, PostgreSQL | The unprivileged database service account and superuser role. In Linux, it runs the PostgreSQL server processes without root privileges. In PostgreSQL, it acts as the administrative superuser role used during database dump and restore operations. |
| `forgejo-admin` | Forgejo | The application administrator account inside the Forgejo web server (stored in PostgreSQL). Provisioned automatically on first boot by [`build-appliance.sh`](./build-appliance.sh) using the password stored in Apple Keychain (`$FORGEJO_ADMIN_PASSWORD_KEY`). |

### Google Social Auth & User Provisioning

* **Authorized users:** End users authenticate via **Google Social Auth** (rather than local Forgejo username/password fields) using a personal `@gmail.com` or Google Workspace account explicitly added to your Google Cloud OAuth **Test users** list (free, no billing or Google verification required, up to 100 users).
* **Guided OAuth registration & closed local sign-up:** Local password self-registration is disabled (`ALLOW_ONLY_EXTERNAL_REGISTRATION = true`, `SHOW_REGISTRATION_BUTTON = false`). Setting `ENABLE_AUTO_REGISTRATION = false` lets each newly authorized Google user choose their preferred Forgejo username once on first sign-in (since Forgejo does not allow OAuth users to rename themselves afterward).
* **Break-glass admin:** The local `forgejo-admin` account remains available for break-glass site administration.

### Tailscale, OAuth, and TLS Details

* **MagicDNS & HTTPS:** MagicDNS maps human-readable hostnames (`YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN`) to Tailscale IPs and must be enabled before activating Tailscale HTTPS Certificates. Enabling HTTPS allows `tsbridge` to acquire Let's Encrypt certificates and proxy TLS traffic directly to `/run/forgejo/forgejo.sock` without exposing ports 80/443 or configuring ACME DNS challenges. All web traffic and git operations in the appliance depend on these features.
* **Server identity via Tags:** By default, Tailscale devices belong to individual users. Declaring a server tag (e.g., `tag:myservers`) assigns a persistent server identity not tied to any personal account and whose keys don't expire.
* **Why OAuth instead of Auth Keys:** `tsbridge` recommends OAuth over static Auth Keys. Auth Keys expire after at most 90 days and require manual rotation, whereas an OAuth client secret is permanent, hands-off, and enables [`teardown-appliance.sh --purge`](./teardown-appliance.sh) to evict node registrations via the Tailscale API.
* **Let's Encrypt rate limits:** Let's Encrypt enforces a **limit of 5 certificates per hostname over a rolling 7-day period**. Standard [`teardown-appliance.sh`](./teardown-appliance.sh) preserves the TLS certificate in Keychain to avoid hitting this quota. Repeatedly running `--purge` and rebuilding requests a new certificate each time; if you hit the limit, inspect recent issuances for `YOUR_TAILSCALE_MACHINE_NAME.YOUR_TAILNET_DOMAIN` on [crt.sh](https://crt.sh), then either wait for the oldest issuance to age out or temporarily rename `TS_MACHINE_NAME` in [`config.env`](./config.env) and [`forgejo-appliance.yml`](./forgejo-appliance.yml).

### MagicDNS Collision Mitigation

When tearing down a VM, Tailscale's global MagicDNS table holds an active lease on the hostname for a few minutes. Spinning up a new VM too quickly causes a collision, resulting in a `-1` suffix appended to the hostname (e.g., `forgejo-appliance-1`). [`teardown-appliance.sh`](./teardown-appliance.sh) has a `--purge` command-line option which adds the necessary 3-minute delay to guarantee a clean slate.

### Issues

* **Git Transport Protocols:** This appliance **only** supports Git over HTTPS (authenticated with Forgejo application tokens) and does **not** support Git over SSH. Because `tsbridge` proxies HTTPS traffic exclusively and SSH is disabled (`DISABLE_SSH = true`), enabling Git over SSH would require architectural changes beyond the scope of this blueprint.
* **Local macOS terminal required:** Due to Apple Security Framework constraints, [`build-appliance.sh`](./build-appliance.sh), [`teardown-appliance.sh`](./teardown-appliance.sh), [`store-ts-oauth-client-secret.sh`](./store-ts-oauth-client-secret.sh), [`store-forgejo-admin-password.sh`](./store-forgejo-admin-password.sh), and [`store-borg-passphrase.sh`](./store-borg-passphrase.sh) must be run directly from a local Mac terminal, not remotely over SSH.
* **Keychain Access vs. Apple Passwords:** Keychain items created by these scripts appear in **Keychain Access**, not the Apple Passwords app.
* **VM access without SSH:** SSH is disabled inside the appliance. Connect locally with `orb -m forgejo-appliance`, or remotely by SSHing into the host Mac first and then running `orb -m forgejo-appliance`.
* **Google SMTP & App Passwords:** Google SMTP is bundled with Google Workspace and avoids "on behalf of" / "via" spam-triggering headers when using an alternate email alias attached to your primary Workspace admin account (note that aliases do not appear as standalone rows in the top-level **Users** list). Because Google no longer allows account password reuse for third-party apps, a dedicated 16-character App Password is required.
* **rsync.net restricted shell:** Because rsync.net does not provide an interactive shell and hosts versioned Borg binaries (`borg14`), `BORG_REMOTE_PATH="borg14"` is required in [`config.env`](./config.env), and `ssh-copy-id` is unreliable—upload keys with `scp` instead and do not modify `.ssh` or `authorized_keys` permissions on rsync.net.
