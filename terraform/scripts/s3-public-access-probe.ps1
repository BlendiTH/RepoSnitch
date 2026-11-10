<#
  tests whether a public getobject-only bucket policy works in this account by creating one temporary bucket and always removing it.

  usage: .\scripts\s3-public-access-probe.ps1 [-Region us-east-1]
#>
param([string]$Region = 'us-east-1')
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
    [pscustomobject]@{ Code = $code; Output = $out.Trim() }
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

        if ($result.Output -notmatch 'OperationAborted|SlowDown|ServiceUnavailable') {
            return $result
        }

        if ($attempt -eq $MaxAttempts) {
            return $result
        }

        $delay = [Math]::Min(30, 2 * [Math]::Pow(2, $attempt - 1))

        Write-Host "Temporary S3 conflict. Retrying in $delay seconds..."
        Start-Sleep -Seconds $delay
    }
}

$report = New-Object System.Collections.Generic.List[object]
function Add-Result([string]$Step, [bool]$Ok, [string]$Detail) {
    $report.Add([pscustomobject]@{ Step = $Step; Result = $(if ($Ok) { 'OK' } else { 'FAIL' }); Detail = $Detail })
}

$acct = (Invoke-Aws sts get-caller-identity --query Account --output text).Output
if (-not $acct) { throw 'Could not determine account id (are the Learner Lab credentials fresh?)' }
$suffix = -join ((97..122) | Get-Random -Count 6 | ForEach-Object { [char]$_ })
$bucket = "reposnitch-probe-$acct-$suffix"
$tmp    = Join-Path $env:TEMP "s3probe-$suffix"
$bucketCreated = $false
New-Item -ItemType Directory -Force $tmp | Out-Null

function Invoke-Probe {
    # 1. create a temporary bucket
    $createArgs = @('s3api', 'create-bucket', '--bucket', $bucket, '--region', $Region)
    if ($Region -ne 'us-east-1') { $createArgs += @('--create-bucket-configuration', "LocationConstraint=$Region") }
    $r = Invoke-Aws @createArgs
    Add-Result '1 create probe bucket' ($r.Code -eq 0) $r.Output
    if ($r.Code -ne 0) { return }
    $script:bucketCreated = $true

    $r = Invoke-Aws s3api wait bucket-exists --bucket $bucket --region $Region
    if ($r.Code -ne 0) {
        Add-Result 'wait for probe bucket' $false $r.Output
        return
    }

    # 2. upload a dummy object
    $obj = Join-Path $tmp 'probe.txt'
    Set-Content -Path $obj -Value 'probe-not-secret' -Encoding ascii
    $r = Invoke-Aws s3api put-object --bucket $bucket --key probe.txt --body $obj --region $Region
    Add-Result '2 upload dummy object' ($r.Code -eq 0) $r.Output
    if ($r.Code -ne 0) { return }

    # 3. relax the settings that block public policies
    $r = Invoke-AwsWithRetry -AwsArguments @(
        's3api', 'put-public-access-block',
        '--bucket', $bucket,
        '--region', $Region,
        '--public-access-block-configuration',
        'BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=false,RestrictPublicBuckets=false'
    )
    Add-Result '3 relax BlockPublicPolicy/RestrictPublicBuckets' ($r.Code -eq 0) $r.Output
    if ($r.Code -ne 0) { return }

    # 4. attach a getobject-only public policy
    $policyFile = Join-Path $tmp 'policy.json'
    $policy = '{"Version":"2012-10-17","Statement":[{"Sid":"ProbePublicRead","Effect":"Allow","Principal":"*","Action":"s3:GetObject","Resource":"arn:aws:s3:::' + $bucket + '/*"}]}'
    Set-Content -Path $policyFile -Value $policy -Encoding ascii
    $r = Invoke-AwsWithRetry -AwsArguments @(
        's3api', 'put-bucket-policy',
        '--bucket', $bucket,
        '--region', $Region,
        '--policy', "file://$policyFile"
    )
    Add-Result '4 put GetObject-only public policy' ($r.Code -eq 0) $r.Output
    if ($r.Code -ne 0) { return }

    # 5. check whether s3 considers the bucket public
    $r = Invoke-Aws s3api get-bucket-policy-status --bucket $bucket --region $Region --query PolicyStatus.IsPublic --output text
    Add-Result '5 get-bucket-policy-status (informational)' ($r.Code -eq 0) $r.Output

    # 6. verify anonymous object access
    $url  = "https://$bucket.s3.$Region.amazonaws.com/probe.txt"
    $code = ''
    foreach ($i in 1..6) {
        $code = (& curl.exe -s -o NUL -w '%{http_code}' $url)
        if ($code -eq '200') { break }
        Start-Sleep -Seconds 4   # allow policy changes to propagate
    }
    Add-Result '6 anonymous GET of probe.txt (expect 200)' ($code -eq '200') "HTTP $code"

    # 7. verify anonymous bucket listing is denied
    $listCode = (& curl.exe -s -o NUL -w '%{http_code}' "https://$bucket.s3.$Region.amazonaws.com/")
    Add-Result '7 anonymous bucket LISTING (expect 403)' ($listCode -eq '403') "HTTP $listCode"
}

try {
    Invoke-Probe
}

finally {
    # always clean up after the probe
    if ($bucketCreated) {
        $cleanupArgs = @(
            's3',
            'rb',
            "s3://$bucket",
            '--force',
            '--region',
            $Region
        )

        $rb = Invoke-AwsWithRetry -AwsArguments $cleanupArgs
        Add-Result 'cleanup: delete probe bucket' ($rb.Code -eq 0 -or $rb.Output -match 'NoSuchBucket') $rb.Output
    }
    else {
        Add-Result 'cleanup: delete probe bucket' $true 'Skipped because bucket creation did not succeed.'
    }

    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}

$report | Format-Table -AutoSize -Wrap
Write-Host ''
Write-Host 'How to read this:'
Write-Host ' - Step 3 or 4 FAIL with "explicit deny in a service control policy": the organisation forbids public policies. Public bucket is impossible here.'
Write-Host ' - Step 4 FAIL with plain AccessDenied: BlockPublicPolicy is still on (check step 3 / account-level block).'
Write-Host ' - Steps 3-4 OK but step 6 returns 403: something outside the bucket (e.g. an organisation resource control policy) blocks anonymous access.'
Write-Host ' - Steps 3, 4, 6 OK and step 7 is 403: a GetObject-only public bucket works in this account.'

if (@($report | Where-Object { $_.Result -eq 'FAIL' }).Count -gt 0) {
    exit 1
}
