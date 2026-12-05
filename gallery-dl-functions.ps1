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
    if (-not $UrlListBox.Items.Contains($u)) {
      [void]$UrlListBox.Items.Add($u)
    }
  }
  if ($urls) { Add-Log "Added $($urls.Count) URL(s)." }
}

function Test-GalleryDlInstalled {
  try { [void](Get-GalleryDlExecutable); return $true } catch { Add-Log $_.Exception.Message 'ERROR'; return $false }
}

function Save-InfoJsonArchive {
  param(
    [Parameter(Mandatory)]
    [psobject]$InfoJSONFormatted,
    [Parameter(Mandatory)]
    [string]$ArchiveDirectory,
    [Parameter(Mandatory)]
    [string]$UidPrefix
  )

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
      $contentIdFields = @('set_id', 'post_id', 'id', 'user_id')
    }
    'instagram' {
      $uploaderCandidates = @(
        [pscustomobject]@{ Prefix = 'ownerId'; Value = $InfoJSONFormatted.owner_id }
        [pscustomobject]@{ Prefix = 'userId'; Value = $InfoJSONFormatted.user_id }
      )
      $contentIdFields = @('post_id', 'id', 'post_shortcode', 'user_id')
    }
    'twitter' {
      $uploaderCandidates = @(
        [pscustomobject]@{ Prefix = 'authorId'; Value = $InfoJSONFormatted.author.id }
        [pscustomobject]@{ Prefix = 'authorId'; Value = $InfoJSONFormatted.author_id }
        [pscustomobject]@{ Prefix = 'userId'; Value = $InfoJSONFormatted.user_id }
      )
      $contentIdFields = @('tweet_id', 'id', 'user_id')
    }
    default {
      $uploaderCandidates = @(
        [pscustomobject]@{ Prefix = 'authorId'; Value = $InfoJSONFormatted.author.id }
        [pscustomobject]@{ Prefix = 'ownerId'; Value = $InfoJSONFormatted.owner_id }
        [pscustomobject]@{ Prefix = 'upfbid'; Value = $InfoJSONFormatted.user_pfbid }
        [pscustomobject]@{ Prefix = 'userId'; Value = $InfoJSONFormatted.user_id }
      )
      $contentIdFields = @('post_id', 'set_id', 'tweet_id', 'id', 'post_shortcode', 'user_id')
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

function Get-BrowserProfiles {
  $browsers = @{}

  function Get-ChromiumProfiles {
    param([string]$Path)
    if (-not (Test-Path $Path -PathType Container)) { return @() }
    $profiles = @(
      Get-ChildItem -Path $Path -Directory -Filter 'Profile *' -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Name
    )
    if (Test-Path (Join-Path $Path 'Default') -PathType Container) {
      $profiles = @('Default') + $profiles
    }
    return $profiles
  }

  $firefoxProfilesPath = Join-Path $env:APPDATA 'Mozilla\Firefox\Profiles'
  if (Test-Path $firefoxProfilesPath -PathType Container) {
    $profiles = @(
      Get-ChildItem -Path $firefoxProfilesPath -Directory -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty Name
    )
    if ($profiles) { $browsers['firefox'] = $profiles }
  }

  $browserPaths = [ordered]@{
    brave   = Join-Path $env:LOCALAPPDATA 'BraveSoftware\Brave-Browser\User Data'
    chrome  = Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data'
    edge    = Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data'
    vivaldi = Join-Path $env:LOCALAPPDATA 'Vivaldi\User Data'
    opera   = Join-Path $env:APPDATA 'Opera Software\Opera Stable'
  }

  foreach ($browser in $browserPaths.GetEnumerator()) {
    $profiles = @(Get-ChromiumProfiles -Path $browser.Value)
    if ($profiles) { $browsers[$browser.Name] = $profiles }
  }

  if ((Test-Path $browserPaths.opera -PathType Container) -and
    -not $browsers.ContainsKey('opera')) {
    $browsers['opera'] = @('Default')
  }

  return $browsers
}
