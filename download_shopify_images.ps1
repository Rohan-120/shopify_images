param(
    [string]$InputCsv = ".\products_export_1.csv",
    [string]$OutputDir = ".\downloaded_product_images"
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Net.Http

function Get-SafePathSegment {
    param(
        [AllowNull()]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return "unknown"
    }

    $invalidChars = [System.IO.Path]::GetInvalidFileNameChars()
    $safe = $Value.Trim()

    foreach ($char in $invalidChars) {
        $safe = $safe.Replace($char, "_")
    }

    $safe = $safe -replace "\s+", "-"
    $safe = $safe.Trim(" .")

    if ([string]::IsNullOrWhiteSpace($safe)) {
        return "unknown"
    }

    return $safe
}

function Get-ShortHash {
    param(
        [string]$Value
    )

    $sha1 = [System.Security.Cryptography.SHA1]::Create()

    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Value)
        $hashBytes = $sha1.ComputeHash($bytes)
        $hash = [System.BitConverter]::ToString($hashBytes).Replace("-", "").ToLowerInvariant()
        return $hash.Substring(0, 10)
    }
    finally {
        $sha1.Dispose()
    }
}

function Get-PositionLabel {
    param(
        [AllowNull()]
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return "000"
    }

    $parsed = 0
    if ([int]::TryParse($Value.Trim(), [ref]$parsed)) {
        return $parsed.ToString("000")
    }

    return Get-SafePathSegment $Value
}

$csvPath = [System.IO.Path]::GetFullPath($InputCsv)
if (-not (Test-Path -LiteralPath $csvPath)) {
    throw "CSV not found: $csvPath"
}

$outputRoot = [System.IO.Path]::GetFullPath($OutputDir)
$manifestPath = Join-Path $outputRoot "download_manifest.csv"

New-Item -ItemType Directory -Force -Path $outputRoot | Out-Null

$rows = Import-Csv -LiteralPath $csvPath
$downloadItems = foreach ($row in $rows) {
    if ([string]::IsNullOrWhiteSpace($row."Image Src")) {
        continue
    }

    [pscustomobject]@{
        Handle        = $row.Handle
        Url           = $row."Image Src"
        ImagePosition = $row."Image Position"
        ImageAltText  = $row."Image Alt Text"
    }
}

$uniqueItems = $downloadItems | Sort-Object Handle, Url -Unique

$client = [System.Net.Http.HttpClient]::new()
$client.Timeout = [TimeSpan]::FromSeconds(120)
$client.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64) CodexShopifyImageDownloader/1.0")

$manifest = New-Object System.Collections.Generic.List[object]
$total = $uniqueItems.Count
$index = 0

foreach ($item in $uniqueItems) {
    $index++

    $handle = if ([string]::IsNullOrWhiteSpace($item.Handle)) { "unknown-product" } else { $item.Handle }
    $productFolder = Join-Path $outputRoot (Get-SafePathSegment $handle)
    New-Item -ItemType Directory -Force -Path $productFolder | Out-Null

    $status = "downloaded"
    $errorMessage = $null
    $byteCount = $null

    try {
        $uri = [System.Uri]$item.Url
        $originalName = [System.IO.Path]::GetFileName($uri.AbsolutePath)

        if ([string]::IsNullOrWhiteSpace($originalName)) {
            $originalName = "image.jpg"
        }

        $extension = [System.IO.Path]::GetExtension($originalName)
        if ([string]::IsNullOrWhiteSpace($extension)) {
            $extension = ".jpg"
            $originalName = "$originalName$extension"
        }

        $baseName = [System.IO.Path]::GetFileNameWithoutExtension($originalName)
        $safeBaseName = Get-SafePathSegment $baseName
        $positionLabel = Get-PositionLabel $item.ImagePosition
        $shortHash = Get-ShortHash $item.Url

        $outputFileName = "{0}_{1}_{2}{3}" -f $positionLabel, $safeBaseName, $shortHash, $extension
        $outputFilePath = Join-Path $productFolder $outputFileName

        if (Test-Path -LiteralPath $outputFilePath) {
            $status = "skipped_existing"
            $byteCount = (Get-Item -LiteralPath $outputFilePath).Length
        }
        else {
            $bytes = $client.GetByteArrayAsync($item.Url).GetAwaiter().GetResult()
            [System.IO.File]::WriteAllBytes($outputFilePath, $bytes)
            $byteCount = $bytes.Length
        }
    }
    catch {
        $status = "failed"
        $errorMessage = $_.Exception.Message
        $outputFilePath = $null
    }

    $manifest.Add([pscustomobject]@{
        Handle        = $handle
        Url           = $item.Url
        ImagePosition = $item.ImagePosition
        ImageAltText  = $item.ImageAltText
        OutputPath    = $outputFilePath
        Status        = $status
        Bytes         = $byteCount
        Error         = $errorMessage
    })

    if (($index % 25) -eq 0 -or $index -eq $total) {
        Write-Host ("Processed {0} of {1}" -f $index, $total)
    }
}

$client.Dispose()

$manifest | Export-Csv -LiteralPath $manifestPath -NoTypeInformation -Encoding UTF8

$summary = $manifest | Group-Object Status | Sort-Object Name | Select-Object Name, Count
$summary | Format-Table -AutoSize

Write-Host ""
Write-Host "Manifest: $manifestPath"
Write-Host "Product folders: $outputRoot"
