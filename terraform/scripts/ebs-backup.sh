#!/usr/bin/env bash
set -Eeuo pipefail

AWS_REGION="us-east-1"
RETENTION_DAYS=7

MANAGED_BY_TAG="RepoSnitch-Task11-AutoBackup"
BACKUP_POLICY_TAG="Daily-7Day"

LOG_FILE="/var/log/reposnitch-ebs-backup.log"

# configure logging
touch "$LOG_FILE"
chmod 640 "$LOG_FILE"
exec >> "$LOG_FILE" 2>&1

log() {
    printf '[%s] %s\n' \
        "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

trap 'rc=$?; log "ERROR on line ${LINENO}: exit ${rc}"; exit "$rc"' ERR

log "Starting RepoSnitch automated EBS backup"

# verify required commands
for command in aws curl date sync; do
    command -v "$command" >/dev/null 2>&1 || {
        log "Required command missing: $command"
        exit 1
    }
done

# retrieve EC2 instance identity using IMDSv2
IMDS_TOKEN=$(curl -fsS --retry 3 --retry-delay 1 \
    -X PUT \
    "http://169.254.169.254/latest/api/token" \
    -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")

INSTANCE_ID=$(curl -fsS \
    -H "X-aws-ec2-metadata-token: ${IMDS_TOKEN}" \
    "http://169.254.169.254/latest/meta-data/instance-id")

log "Instance ID: $INSTANCE_ID"

# discover the root EBS volume dynamically
ROOT_DEVICE=$(aws ec2 describe-instances \
    --instance-ids "$INSTANCE_ID" \
    --region "$AWS_REGION" \
    --query "Reservations[0].Instances[0].RootDeviceName" \
    --output text)

VOLUME_ID=$(aws ec2 describe-instances \
    --instance-ids "$INSTANCE_ID" \
    --region "$AWS_REGION" \
    --query "Reservations[0].Instances[0].BlockDeviceMappings[?DeviceName=='${ROOT_DEVICE}'].Ebs.VolumeId | [0]" \
    --output text)

if [[ ! "$VOLUME_ID" =~ ^vol-[0-9a-f]+$ ]]; then
    log "Could not identify the root EBS volume"
    exit 1
fi

log "Root volume: $VOLUME_ID"

# flush pending filesystem writes before snapshot creation
sync

# generate a unique snapshot name
TIMESTAMP=$(date -u +'%Y%m%dT%H%M%SZ')

# create the automated EBS snapshot
SNAPSHOT_ID=$(aws ec2 create-snapshot \
    --volume-id "$VOLUME_ID" \
    --description "Automated RepoSnitch EBS backup - 7 day retention" \
    --tag-specifications \
    "ResourceType=snapshot,Tags=[{Key=Name,Value=RepoSnitch-Backup-${TIMESTAMP}},{Key=Project,Value=RepoSnitch},{Key=ManagedBy,Value=${MANAGED_BY_TAG}},{Key=BackupPolicy,Value=${BACKUP_POLICY_TAG}},{Key=SourceInstanceId,Value=${INSTANCE_ID}},{Key=SourceVolumeId,Value=${VOLUME_ID}}]" \
    --region "$AWS_REGION" \
    --query "SnapshotId" \
    --output text)

log "Created snapshot: $SNAPSHOT_ID"

# wait for the new snapshot to complete
aws ec2 wait snapshot-completed \
    --snapshot-ids "$SNAPSHOT_ID" \
    --region "$AWS_REGION"

log "Snapshot completed successfully: $SNAPSHOT_ID"

# calculate the seven-day retention cutoff
CUTOFF_EPOCH=$(date -u -d "${RETENTION_DAYS} days ago" +%s)

# find only completed snapshots managed by this backup policy
SNAPSHOTS=$(aws ec2 describe-snapshots \
    --owner-ids self \
    --filters \
        "Name=volume-id,Values=${VOLUME_ID}" \
        "Name=tag:ManagedBy,Values=${MANAGED_BY_TAG}" \
        "Name=tag:BackupPolicy,Values=${BACKUP_POLICY_TAG}" \
    --region "$AWS_REGION" \
    --query "Snapshots[?State=='completed'].[SnapshotId,StartTime]" \
    --output text)

# delete snapshots older than seven days
if [[ -n "$SNAPSHOTS" ]]; then
    while IFS=$'\t' read -r OLD_SNAPSHOT_ID START_TIME; do
        [[ -z "$OLD_SNAPSHOT_ID" ]] && continue

        SNAPSHOT_EPOCH=$(date -u -d "$START_TIME" +%s)

        if (( SNAPSHOT_EPOCH < CUTOFF_EPOCH )); then
            log "Deleting expired snapshot: $OLD_SNAPSHOT_ID"

            aws ec2 delete-snapshot \
                --snapshot-id "$OLD_SNAPSHOT_ID" \
                --region "$AWS_REGION"
        fi
    done <<< "$SNAPSHOTS"
fi

log "Backup and seven-day retention processing completed"