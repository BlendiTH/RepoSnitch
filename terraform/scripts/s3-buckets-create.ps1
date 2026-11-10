<#
  creates the reposnitch s3 buckets terraform manages bucket settings and policies.

  inputs set by terraform local-exec:
  PUBLIC_BUCKET, PRIVATE_BUCKET, AWS_DEFAULT_REGION, PROJECT_NAME
#>
$ErrorActionPreference = 'Stop'

function Invoke-Aws {
    # runs aws without treating stderr as a terminating error.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out  = & aws @args 2>&1 | Out-String
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prev
    }
    [pscustomobject]@{ Code = $code; Output = $out.Trim() }
}

$region = $env:AWS_DEFAULT_REGION
if (-not $region) { throw 'AWS_DEFAULT_REGION is not set' }

function Initialize-S3Bucket([string]$Name) {
    if ($Name -notmatch '^reposnitch-[a-z0-9.-]+$') {
        throw "Refusing unexpected bucket name: '$Name'"
    }

    $head = Invoke-Aws s3api head-bucket --bucket $Name --region $region
    if ($head.Code -eq 0) {
        Write-Host "Bucket already exists, leaving it as is: $Name"
        return
    }

    $createArgs = @('s3api', 'create-bucket', '--bucket', $Name, '--region', $region)
    # us-east-1 omits the location constraint; other regions require it.
    if ($region -ne 'us-east-1') {
        $createArgs += @('--create-bucket-configuration', "LocationConstraint=$region")
    }

    $create = Invoke-Aws @createArgs
    if ($create.Code -ne 0) { throw "create-bucket failed for ${Name}: $($create.Output)" }

    $wait = Invoke-Aws s3api wait bucket-exists --bucket $Name --region $region
    if ($wait.Code -ne 0) { throw "bucket-exists wait failed for ${Name}: $($wait.Output)" }

    Write-Host "Created bucket: $Name"
}

function Set-BucketTags([string]$Name, [string]$Access) {
    $label = if ($Access -eq "Private") {
        "protected"
    } else {
        "public"
    }

    $tagging = @{
        TagSet = @(
            @{ Key = "Name";      Value = "$($env:PROJECT_NAME)-$label-storage" },
            @{ Key = "Access";    Value = $Access },
            @{ Key = "Project";   Value = $env:PROJECT_NAME },
            @{ Key = "ManagedBy"; Value = "Terraform" }
        )
    } | ConvertTo-Json -Depth 5 -Compress

    $tempFile = Join-Path $env:TEMP (
        "reposnitch-s3-tags-" + [guid]::NewGuid().ToString("N") + ".json"
    )

    try {
        [System.IO.File]::WriteAllText(
            $tempFile,
            $tagging,
            (New-Object System.Text.UTF8Encoding($false))
        )

        $result = Invoke-Aws s3api put-bucket-tagging `
            --bucket $Name `
            --tagging "file://$tempFile" `
            --region $region

        if ($result.Code -ne 0) {
            throw "Tagging failed for ${Name}: $($result.Output)"
        }
    }
    finally {
        Remove-Item $tempFile -Force -ErrorAction SilentlyContinue
    }
}

try {
    if (-not $env:PROJECT_NAME) {
        throw "PROJECT_NAME is not set"
    }

    Initialize-S3Bucket $env:PUBLIC_BUCKET
    Initialize-S3Bucket $env:PRIVATE_BUCKET

    Set-BucketTags $env:PUBLIC_BUCKET "Public"
    Set-BucketTags $env:PRIVATE_BUCKET "Private"
}

catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
exit 0
