$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$Region = $env:AWS_REGION
$InstanceId = $env:INSTANCE_ID
$Bucket = $env:PRIVATE_BUCKET

$Files = @(
    @{
        Path = $env:BACKUP_SCRIPT_PATH
        Key  = "task11/ebs-backup.sh"
    },
    @{
        Path = $env:BACKUP_SERVICE_PATH
        Key  = "task11/rs-ebs-backup.service"
    },
    @{
        Path = $env:BACKUP_TIMER_PATH
        Key  = "task11/rs-ebs-backup.timer"
    }
)

foreach ($value in @($Region, $InstanceId, $Bucket)) {
    if ([string]::IsNullOrWhiteSpace($value)) {
        throw "Missing required environment variable."
    }
}

function Invoke-AwsCli {
    param(
        [Parameter(Mandatory)]
        [string[]]$Arguments
    )

    $output = & aws @Arguments 2>&1
    $exitCode = $LASTEXITCODE

    $text = ($output | Out-String).Trim()

    if ($exitCode -ne 0) {
        throw "AWS CLI command failed: $text"
    }

    return $text
}

# upload backup files to the existing protected S3 bucket.
foreach ($file in $Files) {
    if (-not (Test-Path -LiteralPath $file.Path)) {
        throw "Backup file not found: $($file.Path)"
    }

    Write-Host "Uploading $($file.Key)..."

    Invoke-AwsCli -Arguments @(
        "s3", "cp",
        $file.Path,
        "s3://$Bucket/$($file.Key)",
        "--region", $Region,
        "--sse", "AES256",
        "--only-show-errors"
    ) | Out-Null
}

# commands executed remotely on the EC2 instance.
$remoteCommands = @'
set -eu

install -d -m 0755 /usr/local/sbin

aws s3 cp "s3://__BUCKET__/task11/ebs-backup.sh" /usr/local/sbin/reposnitch-ebs-backup.sh --region __REGION__ --only-show-errors
aws s3 cp "s3://__BUCKET__/task11/rs-ebs-backup.service" /etc/systemd/system/rs-ebs-backup.service --region __REGION__ --only-show-errors
aws s3 cp "s3://__BUCKET__/task11/rs-ebs-backup.timer" /etc/systemd/system/rs-ebs-backup.timer --region __REGION__ --only-show-errors
# convert Windows CRLF line endings to Linux LF
sed -i 's/\r$//' /usr/local/sbin/reposnitch-ebs-backup.sh
sed -i 's/\r$//' /etc/systemd/system/rs-ebs-backup.service
sed -i 's/\r$//' /etc/systemd/system/rs-ebs-backup.timer

chown root:root /usr/local/sbin/reposnitch-ebs-backup.sh
chown root:root /etc/systemd/system/rs-ebs-backup.service /etc/systemd/system/rs-ebs-backup.timer

chmod 0750 /usr/local/sbin/reposnitch-ebs-backup.sh
chmod 0644 /etc/systemd/system/rs-ebs-backup.service /etc/systemd/system/rs-ebs-backup.timer

systemd-analyze verify /etc/systemd/system/rs-ebs-backup.service /etc/systemd/system/rs-ebs-backup.timer

systemctl daemon-reload
systemctl enable --now rs-ebs-backup.timer

systemctl is-enabled rs-ebs-backup.timer
systemctl show rs-ebs-backup.timer -p ActiveState -p SubState -p NextElapseUSecRealtime
'@

$remoteCommands = $remoteCommands.Replace("__BUCKET__", $Bucket)
$remoteCommands = $remoteCommands.Replace("__REGION__", $Region)
$remoteCommands = $remoteCommands -replace "`r", ""

$parameterFile = Join-Path $env:TEMP "reposnitch-task11-ssm-params.json"

$parameters = @{
    commands = @($remoteCommands)
} | ConvertTo-Json -Depth 5

Set-Content -LiteralPath $parameterFile -Value $parameters -Encoding ascii

try {
    Write-Host "Sending backup installation command to $InstanceId..."

    $commandId = Invoke-AwsCli -Arguments @(
        "ssm", "send-command",
        "--instance-ids", $InstanceId,
        "--document-name", "AWS-RunShellScript",
        "--parameters", "file://$parameterFile",
        "--region", $Region,
        "--query", "Command.CommandId",
        "--output", "text"
    )

    Write-Host "SSM Command ID: $commandId"

    $terminalStatuses = @(
        "Success",
        "Cancelled",
        "TimedOut",
        "Failed",
        "Undeliverable",
        "Terminated",
        "DeliveryTimedOut",
        "ExecutionTimedOut"
    )

    $deadline = (Get-Date).AddMinutes(10)
    $status = "Pending"

    Write-Host "Waiting for SSM execution..."

    do {
        Start-Sleep -Seconds 5

        $status = Invoke-AwsCli -Arguments @(
            "ssm", "list-command-invocations",
            "--command-id", $commandId,
            "--details",
            "--region", $Region,
            "--query", "CommandInvocations[0].Status",
            "--output", "text"
        )

        if ([string]::IsNullOrWhiteSpace($status) -or $status -eq "None") {
            $status = "Pending"
        }

        Write-Host "Current SSM status: $status"

    } while (
        $status -notin $terminalStatuses -and
        (Get-Date) -lt $deadline
    )

    if ($status -notin $terminalStatuses) {
        throw "Timed out waiting for SSM command completion."
    }

    $resultJson = Invoke-AwsCli -Arguments @(
        "ssm", "get-command-invocation",
        "--command-id", $commandId,
        "--instance-id", $InstanceId,
        "--region", $Region,
        "--output", "json"
    )

    $result = $resultJson | ConvertFrom-Json

    Write-Host "`nRemote output:"
    Write-Host $result.StandardOutputContent

    if ($result.Status -ne "Success") {
        Write-Host "`nRemote error:"
        Write-Host $result.StandardErrorContent

        throw "Backup installation failed. SSM status: $($result.Status)"
    }

    Write-Host "`nRepoSnitch backup timer installed successfully."
}
finally {
    Remove-Item -LiteralPath $parameterFile -ErrorAction SilentlyContinue
}