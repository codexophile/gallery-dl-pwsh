function Get-GalleryDlExecutable {
  $candidates = @()
  $cmd = Get-Command gallery-dl -ErrorAction SilentlyContinue
  if ($cmd) { $candidates += $cmd.Source }
  $candidates += @(
    "$env:APPDATA\Python\Scripts\gallery-dl.exe",
    "$env:LOCALAPPDATA\Programs\Python\Python*\Scripts\gallery-dl.exe"
  ) | ForEach-Object { Get-Item -Path $_ -ErrorAction SilentlyContinue } | ForEach-Object FullName
  $exe = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
  if (-not $exe) { throw 'gallery-dl executable not found. Install with: pip install gallery-dl' }
  return $exe
}

function Add-Log {
  param([string]$Message, [string]$Level = 'INFO')
  $ts = (Get-Date).ToString('HH:mm:ss')
  $line = "[$ts][$Level] $Message"
  $LogBox.AppendText("$line`r`n")
  $LogBox.UpdateLayout()
  $LogBox.ScrollToEnd()
}

function Add-UrlsFromText {
  param([string]$Text)
  if (-not $Text) { return }
  $urls = $Text -split "`r?`n|," |
    Where-Object { $_ -match '\S' } |
      ForEach-Object { $_.Trim() } |
        Where-Object { $_ -match '^https?://' } |
          Select-Object -Unique
  foreach ($u in $urls) {
    $existingItem = $script:UrlItems | Where-Object { $_.Url -eq $u } | Select-Object -First 1
    if (-not $existingItem) {
      [void]$script:UrlItems.Add([pscustomobject]@{
        Url    = $u
        Status = 'Pending'
      })
    }
  }
  if ($urls) { Refresh-UrlList }
  if ($urls) { Add-Log "Added $($urls.Count) URL(s)." }
}

function Test-GalleryDlInstalled {
  try { [void](Get-GalleryDlExecutable); return $true } catch { Add-Log $_.Exception.Message 'ERROR'; return $false }
}

<#
.SYNOPSIS
Archives gallery-dl metadata without dropping fields.

.DESCRIPTION
Combines per-media metadata with related gallery metadata, preferring
per-media values, then writes the complete object to a uniquely named archive
file. Gallery metadata supplies fields such as first_photo_id when a media item
does not provide them itself.

.PARAMETER InfoJSONFormatted
The [psobject] gallery or media metadata object to archive.

.PARAMETER ArchiveDirectory
The [string] directory where the archive file is written.

.PARAMETER UidPrefix
The [string] prefix used in the unique part of the archive filename.

.PARAMETER FallbackMetadata
The optional [psobject] related gallery metadata used to fill fields absent
from the media metadata.

.OUTPUTS
[string] The full path to the archived JSON file.

.EXAMPLE
$archivePath = Save-InfoJsonArchive -InfoJSONFormatted $mediaMetadata `
  -ArchiveDirectory '.\archive' -UidPrefix 'GfmsUid' `
  -FallbackMetadata $galleryMetadata
#>
function Save-InfoJsonArchive {
  param(
    [Parameter(Mandatory)]
    [psobject]$InfoJSONFormatted,
    [Parameter(Mandatory)]
    [string]$ArchiveDirectory,
    [Parameter(Mandatory)]
    [string]$UidPrefix,
    [psobject]$FallbackMetadata
  )

  if ($FallbackMetadata) {
    $combinedMetadata = [ordered]@{}
    foreach ($property in $FallbackMetadata.PSObject.Properties) {
      $combinedMetadata[$property.Name] = $property.Value
    }
    foreach ($property in $InfoJSONFormatted.PSObject.Properties) {
      if (-not $combinedMetadata.Contains($property.Name) -or
        $null -ne $property.Value) {
        $combinedMetadata[$property.Name] = $property.Value
      }
    }
    $InfoJSONFormatted = [pscustomobject]$combinedMetadata
  }

  $extractorName = [string]$InfoJSONFormatted.category
  if (-not $extractorName) {
    $extractorName = [string]$InfoJSONFormatted.extractor
  }
  if (-not $extractorName) {
    throw 'The info.json metadata does not contain an extractor category.'
  }

  switch ($extractorName.ToLowerInvariant()) {
    'facebook' {
      $uploaderCandidates = @(
        [pscustomobject]@{ Prefix = 'upfbid'; Value = $InfoJSONFormatted.user_pfbid }
        [pscustomobject]@{ Prefix = 'userId'; Value = $InfoJSONFormatted.user_id }
      )
      $contentIdFields = @(
        'id', 'media_id', 'photo_id', 'video_id', 'first_photo_id',
        'set_id', 'post_id', 'user_id'
      )
    }
    'instagram' {
      $uploaderCandidates = @(
        [pscustomobject]@{ Prefix = 'ownerId'; Value = $InfoJSONFormatted.owner_id }
        [pscustomobject]@{ Prefix = 'userId'; Value = $InfoJSONFormatted.user_id }
      )
      $contentIdFields = @('id', 'media_id', 'post_id', 'post_shortcode', 'user_id')
    }
    'twitter' {
      $uploaderCandidates = @(
        [pscustomobject]@{ Prefix = 'authorId'; Value = $InfoJSONFormatted.author.id }
        [pscustomobject]@{ Prefix = 'authorId'; Value = $InfoJSONFormatted.author_id }
        [pscustomobject]@{ Prefix = 'userId'; Value = $InfoJSONFormatted.user_id }
      )
      $contentIdFields = @('media_id', 'id', 'tweet_id', 'user_id')
    }
    default {
      $uploaderCandidates = @(
        [pscustomobject]@{ Prefix = 'authorId'; Value = $InfoJSONFormatted.author.id }
        [pscustomobject]@{ Prefix = 'ownerId'; Value = $InfoJSONFormatted.owner_id }
        [pscustomobject]@{ Prefix = 'upfbid'; Value = $InfoJSONFormatted.user_pfbid }
        [pscustomobject]@{ Prefix = 'userId'; Value = $InfoJSONFormatted.user_id }
      )
      $contentIdFields = @(
        'media_id', 'photo_id', 'video_id', 'id', 'first_photo_id',
        'post_id', 'set_id', 'tweet_id', 'post_shortcode', 'user_id'
      )
    }
  }

  $uploader = $null
  foreach ($candidate in $uploaderCandidates) {
    if ($null -ne $candidate.Value -and "$($candidate.Value)".Trim()) {
      $uploader = '{0}_{1}' -f $candidate.Prefix, $candidate.Value
      break
    }
  }
  if (-not $uploader) {
    throw "The $extractorName info.json metadata does not contain a supported uploader ID."
  }

  $contentId = $null
  foreach ($field in $contentIdFields) {
    $value = $InfoJSONFormatted.$field
    if ($null -ne $value -and "$value".Trim()) {
      $contentId = [string]$value
      break
    }
  }
  if (-not $contentId) {
    throw "The $extractorName info.json metadata does not contain a supported post, set, or tweet ID."
  }

  $safeName = {
    param([string]$Value)
    ($Value -replace '[<>:"/\\|?*\x00-\x1F]', '_').Trim().TrimEnd('.')
  }
  $uploader = & $safeName $uploader
  $extractorName = & $safeName $extractorName
  $contentId = & $safeName $contentId
  if (-not $uploader -or -not $extractorName -or -not $contentId) {
    throw 'The info.json metadata produced an empty or invalid archive filename component.'
  }

  if (-not (Test-Path -LiteralPath $ArchiveDirectory -PathType Container)) {
    New-Item -ItemType Directory -Path $ArchiveDirectory -Force -ErrorAction Stop | Out-Null
  }

  $uniqueId = Get-UniqueId
  $fileName = '{0} - ({1}){2}-{3}_{4}.info.json' -f $uploader, $extractorName, $contentId, $UidPrefix, $uniqueId
  $InfoJsonPath = Join-Path $ArchiveDirectory $fileName
  if (Test-Path -LiteralPath $InfoJsonPath) {
    throw "An info.json archive already exists at '$InfoJsonPath'."
  }

  $InfoJSONFormatted |
    ConvertTo-Json -Depth 100 -ErrorAction Stop |
      Out-File -LiteralPath $InfoJsonPath -Encoding utf8 -ErrorAction Stop
  return $InfoJsonPath
}

<#
.SYNOPSIS
Finds gallery-dl per-media metadata sidecars for downloaded files.

.DESCRIPTION
Returns newly written JSON sidecars created by gallery-dl's metadata
postprocessor. The sidecar is adjacent to its media file and has a .json
suffix.

.PARAMETER MediaPaths
Downloaded [string] media file paths to check.

.PARAMETER NotBeforeUtc
The [datetime] earliest acceptable sidecar modification time.

.OUTPUTS
[string[]] Unique full paths to matching metadata sidecars.

.EXAMPLE
$metadataPaths = Get-MediaMetadataJsonPaths -MediaPaths $downloadedFiles `
  -NotBeforeUtc $downloadStartedAt
#>
function Get-MediaMetadataJsonPaths {
  param(
    [Parameter(Mandatory)]
    [AllowEmptyCollection()]
    [string[]]$MediaPaths,
    [Parameter(Mandatory)]
    [datetime]$NotBeforeUtc
  )

  $metadataJsonPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  foreach ($mediaPath in $MediaPaths) {
    if (-not $mediaPath) { continue }

    $metadataJsonPath = [System.IO.Path]::GetFullPath("$mediaPath.json")
    if (Test-Path -LiteralPath $metadataJsonPath -PathType Leaf) {
      $metadataJson = Get-Item -LiteralPath $metadataJsonPath -ErrorAction Stop
      if ($metadataJson.LastWriteTimeUtc -ge $NotBeforeUtc) {
        [void]$metadataJsonPaths.Add($metadataJson.FullName)
      }
    }
  }

  return @($metadataJsonPaths)
}

function Get-InfoJsonPaths {
  param(
    [Parameter(Mandatory)]
    [AllowEmptyCollection()]
    [string[]]$MediaPaths,
    [Parameter(Mandatory)]
    [string]$Destination,
    [Parameter(Mandatory)]
    [datetime]$NotBeforeUtc
  )

  $destinationPath = [System.IO.Path]::GetFullPath($Destination).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
  $infoJsonPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

  foreach ($mediaPath in $MediaPaths) {
    if (-not $mediaPath) { continue }
    if (-not [System.IO.Path]::IsPathRooted($mediaPath)) {
      $mediaPath = Join-Path $Destination $mediaPath
    }

    $mediaPath = [System.IO.Path]::GetFullPath($mediaPath)
    if (Test-Path -LiteralPath $mediaPath -PathType Container) {
      $directory = $mediaPath
    }
    elseif ($mediaPath.EndsWith([System.IO.Path]::DirectorySeparatorChar) -or
      $mediaPath.EndsWith([System.IO.Path]::AltDirectorySeparatorChar)) {
      $directory = $mediaPath.TrimEnd('\', '/')
    }
    else {
      $directory = [System.IO.Path]::GetDirectoryName($mediaPath)
    }

    while ($directory -and
      ($directory + [System.IO.Path]::DirectorySeparatorChar).StartsWith(
        $destinationPath,
        [System.StringComparison]::OrdinalIgnoreCase
      )) {
      $infoJsonPath = Join-Path $directory 'info.json'
      if (Test-Path -LiteralPath $infoJsonPath -PathType Leaf) {
        $infoJson = Get-Item -LiteralPath $infoJsonPath -ErrorAction Stop
        if ($infoJson.LastWriteTimeUtc -ge $NotBeforeUtc) {
          [void]$infoJsonPaths.Add($infoJson.FullName)
        }
      }

      if ([string]::Equals(
        $directory.TrimEnd('\', '/'),
        $destinationPath.TrimEnd('\', '/'),
        [System.StringComparison]::OrdinalIgnoreCase
      )) {
        break
      }
      $directory = [System.IO.Path]::GetDirectoryName($directory)
    }
  }

  return @($infoJsonPaths)
}