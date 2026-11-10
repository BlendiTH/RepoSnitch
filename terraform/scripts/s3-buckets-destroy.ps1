<#
  empties and deletes the RepoSnitch S3 buckets during terraform destroy.

  inputs set by terraform local-exec:
  PUBLIC_BUCKET, PRIVATE_BUCKET, AWS_DEFAULT_REGION

  note: force removal does not purge object versions or delete markers.
#>
$ErrorActionPreference = 'Stop'

function Invoke-Aws {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out  = & aws @args 2>&1 | Out-String
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prev
    }

    [pscustomobject]@{
        Code   = $code
        Output = $out.Trim()
    }
}

function Invoke-AwsWithRetry {
    param(
        [string[]]$AwsArguments,
        [int]$MaxAttempts = 6
    )

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $result = Invoke-Aws @AwsArguments

        if ($result.Code -eq 0) {
            return $result
        }

        if ($result.Output -notmatch 'OperationAborted|SlowDown|ServiceUnavailable|RequestTimeout|InternalError') {
            return $result
        }

        if ($attempt -eq $MaxAttempts) {
            return $result
        }

        $delay = [Math]::Min(30, 2 * [Math]::Pow(2, $attempt - 1))
        Write-Host "Temporary S3 error. Retrying in $delay seconds..."
        Start-Sleep -Seconds $delay
    }
}

$region = $env:AWS_DEFAULT_REGION
if (-not $region) {
    throw 'AWS_DEFAULT_REGION is not set'
}

function Remove-Bucket([string]$Name) {
    # only allow the RepoSnitch public/protected bucket naming pattern.
    if ($Name -notmatch '^reposnitch-(public|protected)-[0-9]{12}-[a-z0-9-]+$') {
        throw "Refusing unexpected bucket name: '$Name'"
    }

    $head = Invoke-Aws s3api head-bucket --bucket $Name --region $region
    if ($head.Code -ne 0) {
        if ($head.Output -match '404|Not Found|NoSuchBucket') {
            Write-Host "Already gone: $Name"
            return
        }

        throw "Cannot access ${Name}: $($head.Output)"
    }

    $deleteArgs = @(
        's3', 'rb',
        "s3://$Name",
        '--force',
        '--region', $region
    )

    $result = Invoke-AwsWithRetry -AwsArguments $deleteArgs
    if ($result.Code -ne 0) {
        throw "Deleting ${Name} failed: $($result.Output)"
    }

    Write-Host "Emptied and deleted: $Name"
}

try {
    Remove-Bucket $env:PUBLIC_BUCKET
    Remove-Bucket $env:PRIVATE_BUCKET
}

catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

exit 0