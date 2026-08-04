# Borg Nextcloud Backup

This directory contains a Bash script for creating Borg backups of a source directory, typically a Nextcloud data directory, to a Borg repository stored on an SMB/CIFS network share.

The main script is:

```bash
./borg_nextcloud_backup.sh
```

## What the Script Does

`borg_nextcloud_backup.sh` performs the following steps:

1. Loads configuration from a `.env` file.
2. Checks that it is running as `root`, because mounting and unmounting SMB shares requires elevated privileges.
3. Verifies required dependencies are installed.
4. Mounts the configured SMB/CIFS share if it is not already mounted.
5. Creates a Borg archive from the configured source directory.
6. Prunes old Borg archives using the configured retention period.
7. Runs a repository-only Borg integrity check.
8. Sends a Telegram notification with the backup result.
9. Unmounts the SMB/CIFS share if the script mounted it.

If the SMB share was already mounted before the script started, the script leaves it mounted.

## Configuration

Configuration is read from `.env` in the same directory as the script:

```bash
borg_backup/.env
```

Create it from the example file:

```bash
cp .env.example .env
```

Then edit `.env` and set real values for your environment.

You can also load a different environment file by setting `ENV_FILE` before running the script:

```bash
ENV_FILE=/path/to/custom.env ./borg_nextcloud_backup.sh
```

## Important Variables

See `.env.example` for the full list of variables and inline explanations.

The most important values are:

- `SRC_DIR`: directory to back up.
- `SRC_TAG`: suffix used in the Borg archive name.
- `WIN_HOST`: SMB/CIFS server address or hostname.
- `WIN_SHARE`: SMB/CIFS share name.
- `MOUNT_POINT`: local mount point for the SMB share.
- `CRED_FILE`: path to the SMB credentials file.
- `BORG_REPO`: Borg repository path.
- `BORG_PASSPHRASE`: Borg repository passphrase.
- `KEEP_DAYS`: archive retention window for `borg prune --keep-within`.
- `TG_CHAT_ID`: Telegram chat ID for notifications.
- `TG_BOT_TOKEN`: Telegram bot token for notifications.

Do not commit real secrets. The `.gitignore` file excludes `.env` and other `.env.*` files while allowing `.env.example`.

## SMB Credentials

The script expects an SMB credentials file, usually:

```bash
/root/.smbcredentials
```

Example format:

```ini
username=your_smb_user
password=your_smb_password
domain=your_domain
```

Restrict access to this file:

```bash
chmod 600 /root/.smbcredentials
```

## Borg Repository Initialization

Before the first backup, initialize the Borg repository after the SMB share is mounted:

```bash
borg init --encryption=repokey-blake2 /mnt/win_backup/borg-repo
```

Use the same repository path and passphrase that you configure in `.env`.

## Dependencies

The script requires:

- `bash`
- `borg`
- `curl`
- `mount`
- `umount`
- `mountpoint`
- `mount.cifs`
- `awk`
- `date`
- `stat`
- `find`

On Debian/Ubuntu systems, the key packages are usually:

```bash
apt install borgbackup cifs-utils curl
```

## Running

Run the script as `root`:

```bash
sudo ./borg_nextcloud_backup.sh
```

The script creates archives with names like:

```text
HOST_TAG-YYYY-MM-DD_HH-MM-SS_SRC_TAG
```

For example:

```text
nextcloud-host-2026-08-04_23-30-00_nextcloud_data
```

## Telegram Notifications

If both `TG_CHAT_ID` and `TG_BOT_TOKEN` are set, the script sends a Telegram message when it exits.

The notification includes:

- host label
- backup status
- Borg archive path
- start time
- finish time
- compressed archive size

If Telegram variables are empty, notifications are skipped.

## Exit and Cleanup Behavior

The script uses an `EXIT` trap. This means it attempts to send a notification and clean up the SMB mount even if the backup, prune, or check step fails.

If `borg create`, `borg prune`, or `borg check --repository-only` fails, the notification status is changed to `FAIL`.

## Notes

The `FULL_BACKUP_DOW` variable is currently present for future full/incremental backup logic. The active Borg workflow is incremental by Borg design: each archive is a snapshot, and Borg deduplicates unchanged data automatically.
