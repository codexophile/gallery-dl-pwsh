[CmdletBinding()]
param(
  [string]$url,
  [string]$destination = 'X:\Pic\gallery-dl',
  [string]$ConfigPath = "$PSScriptRoot\gallery-dl.config.json",
  [string]$Browser,
  [string]$BrowserProfile,
  [ValidateRange(0, 100)]
  [double]$NotificationVolume = 10,
  [ValidateSet('auto-start', 'regular')]
  [string]$mode,
  # [ValidateRange(1, [int]::MaxValue)]
  [int]$TotalCount
)

Clear-Host
Set-Location $PSScriptRoot
. ..\#lib\functions.ps1
. .\gallery-dl-functions.ps1
Show-PassedArgumentTable

foreach ($name in 'TotalCount') {
  if ($PSBoundParameters.ContainsKey($name) -and "$($PSBoundParameters[$name])" -eq '0') {
    [void]$PSBoundParameters.Remove($name)
    Set-Variable -Name $name -Value $null
  }
}


# Get FFmpeg location and add to base parameters
$ffmpegPath = . 'C:\mega\IDEs\powershell\ffmpeg\ffmpeg-find.ps1' -Variety yt-dlp
if ($ffmpegPath) {
  Write-Verbose "Using FFmpeg from: $ffmpegPath"
}
else {
  Write-Host $ffmpegPath
  Write-Warning 'FFmpeg not found.'
}

if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
  Write-Host 'Re-launching script in STA mode for WPF...'
  $psExe = (Get-Process -Id $PID).Path
  $staArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$PSCommandPath")
  foreach ($parameter in @('url', 'destination', 'ConfigPath', 'Browser', 'BrowserProfile', 'NotificationVolume', 'mode', 'TotalCount')) {
    if ($PSBoundParameters.ContainsKey($parameter) -and $null -ne $PSBoundParameters[$parameter]) {
      $value = [string]$PSBoundParameters[$parameter]
      $value = $value -replace '(\\*)"', '$1$1\"'
      $value = $value -replace '(\\+)$', '$1$1'
      $staArgs += @("-$parameter", '"' + $value + '"')
    }
  }
  Start-Process -FilePath $psExe -ArgumentList $staArgs | Out-Null
  exit
}

Add-Type -AssemblyName PresentationCore, PresentationFramework, WindowsBase
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName Microsoft.VisualBasic

if (-not ('GalleryDlOutputCapture' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Diagnostics;

public sealed class GalleryDlOutputCapture
{
  public readonly ConcurrentQueue<string> Output = new ConcurrentQueue<string>();
  public readonly ConcurrentQueue<string> Error = new ConcurrentQueue<string>();
  private readonly Process process;

  public GalleryDlOutputCapture(Process process)
  {
    this.process = process;
    process.OutputDataReceived += OnOutput;
    process.ErrorDataReceived += OnError;
  }

  public void Begin()
  {
    process.BeginOutputReadLine();
    process.BeginErrorReadLine();
  }

  private void OnOutput(object sender, DataReceivedEventArgs args)
  {
    if (args.Data != null) Output.Enqueue(args.Data);
  }

  private void OnError(object sender, DataReceivedEventArgs args)
  {
    if (args.Data != null) Error.Enqueue(args.Data);
  }
}
'@
}

$Window = GuiFromXaml ./main-ui.xaml

# Helper: walk logical tree to collect named elements
function Get-NamedElements {
  param([System.Windows.DependencyObject]$Root)
  $dict = @{}
  function _walk([System.Windows.DependencyObject]$node) {
    if (-not $node) { return }
    $nameProp = $node.GetType().GetProperty('Name')
    if ($nameProp) {
      $val = $nameProp.GetValue($node, $null)
      if ($val) { $dict[$val] = $node }
    }
    foreach ($child in [System.Windows.LogicalTreeHelper]::GetChildren($node)) {
      if ($child -is [System.Windows.DependencyObject]) { _walk $child }
    }
  }
  _walk $Root
  return $dict
}

$controls = Get-NamedElements -Root $Window
Set-Variable -Name UrlListBox -Value $controls['UrlListBox'] -Scope Script
Set-Variable -Name DestPathBox -Value $controls['DestPathBox'] -Scope Script
Set-Variable -Name TotalItemsBox -Value $controls['TotalItemsBox'] -Scope Script
Set-Variable -Name ProgressBar -Value $controls['ProgressBar'] -Scope Script
Set-Variable -Name ProgressLabel -Value $controls['ProgressLabel'] -Scope Script
Set-Variable -Name EtaLabel -Value $controls['EtaLabel'] -Scope Script
Set-Variable -Name LogBox -Value $controls['LogBox'] -Scope Script
Set-Variable -Name CookiesFromBrowserCheckBox -Value $controls['CookiesFromBrowserCheckBox'] -Scope Script
Set-Variable -Name BrowserComboBox -Value $controls['BrowserComboBox'] -Scope Script
Set-Variable -Name BrowserProfileComboBox -Value $controls['BrowserProfileComboBox'] -Scope Script
Set-Variable -Name StatusFilterComboBox -Value $controls['StatusFilterComboBox'] -Scope Script
Set-Variable -Name UrlItems -Value ([System.Collections.Generic.List[object]]::new()) -Scope Script

<#
.SYNOPSIS
Refreshes the visible URL list using the selected status filter.

.DESCRIPTION
Rebuilds the list box from the URL records while leaving the complete URL
collection intact for downloads.

.EXAMPLE
Refresh-UrlList
#>
function Refresh-UrlList {
  $selectedStatus = [string]$StatusFilterComboBox.SelectedItem
  $UrlListBox.Items.Clear()
  foreach ($urlItem in $script:UrlItems) {
    if ($selectedStatus -eq 'All statuses' -or $urlItem.Status -eq $selectedStatus) {
      [void]$UrlListBox.Items.Add($urlItem)
    }
  }
}

foreach ($statusFilter in @('All statuses', 'Failed', 'Passed', 'Pending')) {
  [void]$StatusFilterComboBox.Items.Add($statusFilter)
}
$StatusFilterComboBox.SelectedIndex = 0

$browserProfiles = Get-BrowserProfiles
foreach ($browser in ($browserProfiles.Keys | Sort-Object)) {
  [void]$BrowserComboBox.Items.Add($browser)
}
if ($Browser -and -not $BrowserComboBox.Items.Contains($Browser)) {
  [void]$BrowserComboBox.Items.Add($Browser)
}
if ($BrowserComboBox.Items.Count -gt 0) {
  $BrowserComboBox.SelectedIndex = 0
}

function Update-BrowserProfiles {
  $BrowserProfileComboBox.Items.Clear()
  $browser = [string]$BrowserComboBox.SelectedItem
  if (-not $browser -or -not $browserProfiles.ContainsKey($browser)) { return }
  foreach ($DetectedBrowserProfile in $browserProfiles[$browser]) {
    [void]$BrowserProfileComboBox.Items.Add($DetectedBrowserProfile)
  }
  if ($BrowserProfileComboBox.Items.Count -gt 0) {
    $BrowserProfileComboBox.SelectedIndex = 0
  }
}

function Set-ConfiguredBrowser {
  if (-not $Browser -and -not $BrowserProfile) { return }

  if ($Browser -and -not $BrowserProfile) {
    $browserIndex = $BrowserComboBox.Items.IndexOf($Browser)
    if ($browserIndex -lt 0) {
      Add-Log "Browser is not available: $Browser" 'WARN'
      return
    }

    $BrowserComboBox.SelectedIndex = $browserIndex
    Update-BrowserProfiles
    if ($BrowserProfileComboBox.Items.Count -eq 0) {
      Add-Log "No profiles found for browser: $Browser" 'WARN'
      return
    }

    $CookiesFromBrowserCheckBox.IsChecked = $true
    return
  }

  if (-not $Browser -and $BrowserProfile) {
    $matchingBrowsers = @(
      $browserProfiles.GetEnumerator() |
        Where-Object { $_.Value -contains $BrowserProfile } |
          Select-Object -ExpandProperty Name
    )
    if ($matchingBrowsers.Count -ne 1) {
      Add-Log "Could not uniquely identify a browser for profile: $BrowserProfile" 'WARN'
      return
    }

    $Browser = $matchingBrowsers[0]
  }

  $browserIndex = $BrowserComboBox.Items.IndexOf($Browser)
  if ($browserIndex -lt 0) {
    Add-Log "Browser is not available: $Browser" 'ERROR'
    return
  }

  $BrowserComboBox.SelectedIndex = $browserIndex
  Update-BrowserProfiles
  if (-not $BrowserProfileComboBox.Items.Contains($BrowserProfile)) {
    [void]$BrowserProfileComboBox.Items.Add($BrowserProfile)
  }
  $BrowserProfileComboBox.SelectedItem = $BrowserProfile
  $CookiesFromBrowserCheckBox.IsChecked = $true
}

function Update-BrowserControls {
  $enabled = [bool]$CookiesFromBrowserCheckBox.IsChecked
  $BrowserComboBox.IsEnabled = $enabled
  $BrowserProfileComboBox.IsEnabled = $enabled
}


function Select-Folder {
  $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
  if ($DestPathBox.Text -and (Test-Path $DestPathBox.Text)) { $dialog.SelectedPath = $DestPathBox.Text }
  if ($dialog.ShowDialog() -eq 'OK') { $DestPathBox.Text = $dialog.SelectedPath }
}

function Start-NotificationSound {
  param(
    [Parameter(Mandatory)]
    [string]$Path,
    [ValidateRange(0, 100)]
    [double]$Volume = 100
  )

  if (-not (Test-Path $Path -PathType Leaf)) {
    Add-Log "Notification sound not found: $Path" 'WARN'
    return
  }

  try {
    if ($script:NotificationPlayer) {
      $script:NotificationPlayer.Close()
    }
    $script:NotificationPlayer = [System.Windows.Media.MediaPlayer]::new()
    $script:NotificationPlayer.Volume = $Volume / 100
    $script:NotificationPlayer.Open([System.Uri]::new($Path, [System.UriKind]::Absolute))
    $script:NotificationPlayer.Play()
  }
  catch [System.IO.FileNotFoundException] {
    Add-Log "Notification sound could not be loaded: $Path" 'WARN'
  }
  catch [System.InvalidOperationException] {
    Add-Log "Notification sound could not be played: $Path" 'WARN'
  }
  catch [System.ArgumentException] {
    Add-Log "Notification sound path is invalid: $Path" 'WARN'
  }
}

function ConvertTo-ProcessArgument {
  param([AllowNull()][object]$Value)
  $text = [string]$Value
  $text = $text -replace '(\\*)"', '$1$1\"'
  $text = $text -replace '(\\+)$', '$1$1'
  return '"' + $text + '"'
}

function Update-ProgressDisplay {
  param([pscustomobject]$State)
  $displayTotal = @(
    $State.EstimatedTotal
    $State.Discovered
    $State.Completed
  ) | Measure-Object -Maximum | Select-Object -ExpandProperty Maximum
  $ProgressBar.Maximum = [math]::Max(1, $displayTotal)
  $ProgressBar.Value = [math]::Min($State.Completed, $ProgressBar.Maximum)
  $ProgressLabel.Text = "$($State.Completed)/$displayTotal items"
  if ($State.Completed -eq 0) {
    $EtaLabel.Text = 'ETA: --:--:--'
    return
  }

  $remaining = [math]::Max(0, $displayTotal - $State.Completed)
  if ($remaining -eq 0) {
    $eta = [TimeSpan]::Zero
  }
  else {
    $elapsedSeconds = $State.Stopwatch.Elapsed.TotalSeconds
    if ($elapsedSeconds -le 0) {
      $EtaLabel.Text = 'ETA: --:--:--'
      return
    }
    $itemsPerSecond = $State.Completed / $elapsedSeconds
    $eta = [TimeSpan]::FromSeconds([math]::Ceiling($remaining / $itemsPerSecond))
  }
  $EtaLabel.Text = "ETA: $($eta.ToString('hh\:mm\:ss'))"
}

<#
.SYNOPSIS
Updates download progress and records paths needed to archive metadata.

.DESCRIPTION
Tracks completed media paths for their per-file metadata sidecars and tracks
containing directories for gallery-level info.json files.

.PARAMETER State
The [pscustomobject] current download progress state.

.PARAMETER ProgressEvent
The [string] gallery-dl event name, such as prepare or download.

.PARAMETER Path
The [string] media path reported by gallery-dl.

.EXAMPLE
Update-ItemProgress -State $progressState -ProgressEvent 'download' `
  -Path 'C:\Downloads\image.jpg'
#>
function Update-ItemProgress {
  param(
    [pscustomobject]$State,
    [string]$ProgressEvent,
    [string]$Path
  )
  if ($ProgressEvent -eq 'prepare') {
    $State.Discovered++
    Update-ProgressDisplay -State $State
    Add-Log "Queued item: $Path" 'OUT'
  }
  elseif ($ProgressEvent -eq 'download') {
    $State.Completed++
    Update-ProgressDisplay -State $State
    Add-Log "Downloaded item: $Path" 'OUT'
  }

  if ($ProgressEvent -in @('prepare', 'download') -and $null -ne $State.MediaDirectories) {
    if (Test-Path -LiteralPath $Path -PathType Container) {
      $mediaDirectory = $Path
    }
    elseif ($Path.EndsWith([System.IO.Path]::DirectorySeparatorChar) -or
      $Path.EndsWith([System.IO.Path]::AltDirectorySeparatorChar)) {
      $mediaDirectory = $Path.TrimEnd('\', '/')
    }
    else {
      $mediaDirectory = [System.IO.Path]::GetDirectoryName($Path)
    }
    if ($mediaDirectory) {
      $mediaDirectory = [System.IO.Path]::GetFullPath($mediaDirectory)
      $directoryRoot = [System.IO.Path]::GetPathRoot($mediaDirectory)
      if ($mediaDirectory.Length -gt $directoryRoot.Length) {
        $mediaDirectory = $mediaDirectory.TrimEnd('\', '/')
      }
    }
    if ($mediaDirectory -and -not $State.MediaDirectories.Contains($mediaDirectory)) {
      [void]$State.MediaDirectories.Add($mediaDirectory)
    }
  }

  if ($ProgressEvent -eq 'download' -and $null -ne $State.MediaPaths -and
    -not (Test-Path -LiteralPath $Path -PathType Container)) {
    $mediaPath = [System.IO.Path]::GetFullPath($Path)
    if (-not $State.MediaPaths.Contains($mediaPath)) {
      [void]$State.MediaPaths.Add($mediaPath)
    }
  }
}

function Clear-DownloadOutput {
  param(
    [GalleryDlOutputCapture]$Capture,
    [pscustomobject]$State
  )
  $line = $null
  while ($Capture.Output.TryDequeue([ref]$line)) {
    if ($line.StartsWith('__GDL_PREPARE__')) {
      Update-ItemProgress -State $State -ProgressEvent 'prepare' -Path $line.Substring('__GDL_PREPARE__'.Length)
    }
    elseif ($line.StartsWith('__GDL_DOWNLOAD__')) {
      Update-ItemProgress -State $State -ProgressEvent 'download' -Path $line.Substring('__GDL_DOWNLOAD__'.Length)
    }
    else {
      Add-Log $line 'OUT'
    }
  }
  while ($Capture.Error.TryDequeue([ref]$line)) {
    Add-Log $line 'ERR'
  }
}

<#
.SYNOPSIS
Starts a GUI countdown to close the wrapper after successful downloads.

.DESCRIPTION
Displays the remaining time in the main window and allows the user to cancel
the automatic close.

.PARAMETER Seconds
The number of seconds before the window closes.

.EXAMPLE
Start-AutoCloseCountdown -Seconds 15
#>
function Start-AutoCloseCountdown {
  param(
    [ValidateRange(1, 3600)]
    [int]$Seconds = 15
  )

  $script:AutoCloseSecondsRemaining = $Seconds
  $controls['CountdownLabel'].Text = "Closing in $script:AutoCloseSecondsRemaining seconds..."
  $controls['CountdownLabel'].Visibility = [System.Windows.Visibility]::Visible
  $controls['CancelCountdownBtn'].Visibility = [System.Windows.Visibility]::Visible
  $script:AutoCloseTimer.Start()
}

$script:AutoCloseTimer = [System.Windows.Threading.DispatcherTimer]::new()
$script:AutoCloseTimer.Interval = [TimeSpan]::FromSeconds(1)
$script:AutoCloseTimer.Add_Tick({
    $script:AutoCloseSecondsRemaining--
    if ($script:AutoCloseSecondsRemaining -le 0) {
      $script:AutoCloseTimer.Stop()
      $Window.Close()
      return
    }

    $controls['CountdownLabel'].Text = "Closing in $script:AutoCloseSecondsRemaining seconds..."
  })

function Invoke-Downloads {
  if ($script:AutoCloseTimer.IsEnabled) {
    $script:AutoCloseTimer.Stop()
    $controls['CountdownLabel'].Visibility = [System.Windows.Visibility]::Collapsed
    $controls['CancelCountdownBtn'].Visibility = [System.Windows.Visibility]::Collapsed
  }
  if (-not (Test-GalleryDlInstalled)) { return }
  $dest = $DestPathBox.Text.Trim()
  if (-not $dest) { Add-Log 'Destination path is empty.' 'WARN'; return }
  if (-not (Test-Path $ConfigPath -PathType Leaf)) {
    Add-Log "Configuration file not found: $ConfigPath" 'ERROR'
    return
  }
  try {
    if (-not (Test-Path $dest)) { New-Item -ItemType Directory -Path $dest -Force -ErrorAction Stop | Out-Null }
  }
  catch {
    Add-Log "Cannot access destination path '$dest': $($_.Exception.Message)" 'ERROR'
    return
  }
  $downloadItems = @($script:UrlItems)
  if (-not $downloadItems) { Add-Log 'No URLs to download.' 'WARN'; return }
  $estimatedTotal = $downloadItems.Count
  if ($TotalItemsBox.Text.Trim()) {
    if (-not [int]::TryParse($TotalItemsBox.Text.Trim(), [ref]$estimatedTotal) -or
      $estimatedTotal -le 0) {
      Add-Log 'Total media items must be a positive whole number, or left blank.' 'WARN'
      return
    }
  }
  $galleryDl = Get-GalleryDlExecutable
  Add-Log "Using: $galleryDl"
  Add-Log "Output root: $dest (gallery-dl may create subfolders from the configuration)"
  $total = $downloadItems.Count
  $ProgressBar.Minimum = 0; $ProgressBar.Maximum = 1; $ProgressBar.Value = 0
  $ProgressLabel.Text = '0/0 items'
  $EtaLabel.Text = 'ETA: --:--:--'
  $controls['DownloadBtn'].IsEnabled = $false
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $progressState = [pscustomobject]@{
    EstimatedTotal   = $estimatedTotal
    Discovered       = 0
    Completed        = 0
    Stopwatch        = $sw
    MediaDirectories = [System.Collections.Generic.List[string]]::new()
    MediaPaths       = [System.Collections.Generic.List[string]]::new()
  }
  Update-ProgressDisplay -State $progressState
  $i = 0
  $ErroredCount = 0
  foreach ($downloadItem in $downloadItems) {
    $downloadItem.Status = 'Pending'
    Refresh-UrlList
    $url = $downloadItem.Url
    $i++
    Add-Log "[$i/$total] Downloading $url" 'INFO'
    $completedBeforeUrl = $progressState.Completed
    $progressState.MediaDirectories.Clear()
    $progressState.MediaPaths.Clear()
    $urlFailed = $false
    $dlArgs = @('--config', $ConfigPath)
    if ($ffmpegPath) {
      $ytdlArguments = @('--ffmpeg-location', $ffmpegPath) | ConvertTo-Json -Compress
      $dlArgs += @(
        '--option',
        "downloader.ytdl.cmdline-args=$ytdlArguments"
      )
    }
    if ($CookiesFromBrowserCheckBox.IsChecked) {
      $browser = [string]$BrowserComboBox.SelectedItem
      $DetectedBrowserProfile = [string]$BrowserProfileComboBox.SelectedItem
      if (-not $browser -or -not $DetectedBrowserProfile) {
        Add-Log 'Select a browser and profile, or disable browser cookies.' 'WARN'
        $controls['DownloadBtn'].IsEnabled = $true
        return
      }
      $dlArgs += @('--cookies-from-browser', "$browser`:$DetectedBrowserProfile")
    }
    $dlArgs += @(
      '-d', $dest,
      '--write-info-json',
      '--write-metadata',
      '--postprocessor-option', 'metadata.private=true',
      '--Print', 'prepare:__GDL_PREPARE__{_path}',
      '--Print', 'after:__GDL_DOWNLOAD__{_path}',
      $url
    )
    $dlArgs = @($dlArgs | ForEach-Object { ConvertTo-ProcessArgument $_ })
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $galleryDl
    $psi.Arguments = ($dlArgs -join ' ')
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $downloadStartedAt = [datetime]::UtcNow
    $proc = [System.Diagnostics.Process]::Start($psi)
    $capture = [GalleryDlOutputCapture]::new($proc)
    $capture.Begin()
    while (-not $proc.WaitForExit(100)) {
      Clear-DownloadOutput -Capture $capture -State $progressState
      $Window.Dispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::Background)
    }
    $proc.WaitForExit()
    Clear-DownloadOutput -Capture $capture -State $progressState
    $downloadedForUrl = $progressState.Completed - $completedBeforeUrl
    $infoJsonPaths = @(
      Get-InfoJsonPaths `
        -MediaPaths $progressState.MediaDirectories `
        -Destination $dest `
        -NotBeforeUtc $downloadStartedAt
    )
    $foundMetadataCount = 0
    foreach ($infoJsonPath in $infoJsonPaths) {
      if (-not (Test-Path -LiteralPath $infoJsonPath -PathType Leaf)) {
        continue
      }
      $foundMetadataCount++
      try {
        $InfoJSONFormatted = Get-Content -LiteralPath $infoJsonPath -Raw -Encoding utf8 -ErrorAction Stop |
          ConvertFrom-Json -ErrorAction Stop
        $archivedPath = Save-InfoJsonArchive `
          -InfoJSONFormatted $InfoJSONFormatted `
          -ArchiveDirectory (Join-Path $PSScriptRoot 'archive') `
          -UidPrefix 'GfmsUid'
        Add-Log "Archived info.json: $archivedPath" 'OK'
      }
      catch {
        Add-Log "Could not archive info.json '$infoJsonPath': $($_.Exception.Message)" 'ERROR'
        $ErroredCount++
        $urlFailed = $true
      }
    }

    $mediaMetadataPaths = @(
      Get-MediaMetadataJsonPaths `
        -MediaPaths $progressState.MediaPaths `
        -NotBeforeUtc $downloadStartedAt
    )
    foreach ($mediaMetadataPath in $mediaMetadataPaths) {
      $foundMetadataCount++
      try {
        $MediaMetadata = Get-Content -LiteralPath $mediaMetadataPath -Raw -Encoding utf8 -ErrorAction Stop |
          ConvertFrom-Json -ErrorAction Stop
        $mediaPath = $mediaMetadataPath.Substring(0, $mediaMetadataPath.Length - '.json'.Length)
        $fallbackInfoJsonPath = @(
          Get-InfoJsonPaths `
            -MediaPaths @($mediaPath) `
            -Destination $dest `
            -NotBeforeUtc $downloadStartedAt
        ) | Select-Object -First 1
        $FallbackMetadata = $null
        if ($fallbackInfoJsonPath) {
          $FallbackMetadata = Get-Content -LiteralPath $fallbackInfoJsonPath -Raw -Encoding utf8 -ErrorAction Stop |
            ConvertFrom-Json -ErrorAction Stop
        }

        $archivedPath = Save-InfoJsonArchive `
          -InfoJSONFormatted $MediaMetadata `
          -ArchiveDirectory (Join-Path $PSScriptRoot 'archive') `
          -UidPrefix 'GfmsUid' `
          -FallbackMetadata $FallbackMetadata
        Add-Log "Archived per-media metadata: $archivedPath" 'OK'
      }
      catch {
        Add-Log "Could not archive per-media metadata '$mediaMetadataPath': $($_.Exception.Message)" 'ERROR'
        $ErroredCount++
        $urlFailed = $true
      }
    }
    if ($proc.ExitCode -eq 0 -and $downloadedForUrl -gt 0 -and $foundMetadataCount -eq 0) {
      Add-Log "No gallery or per-media metadata was generated for: $url" 'ERROR'
      $ErroredCount++
      $urlFailed = $true
    }
    if ($proc.ExitCode -eq 0 -and $downloadedForUrl -gt 0) {
      Add-Log "Completed: $url ($downloadedForUrl file(s))" 'OK'
    }
    elseif ($proc.ExitCode -eq 0) {
      Add-Log "No files downloaded for: $url. The URL may contain no accessible media or all files may already exist." 'WARN'
    }
    else {
      Add-Log "Failed (code $($proc.ExitCode)): $url" 'ERROR'
      $ErroredCount++
      $urlFailed = $true
    }
    $downloadItem.Status = if ($urlFailed) { 'Failed' } else { 'Passed' }
    Refresh-UrlList
  }
  $sw.Stop()
  Add-Log "All done in $([math]::Round($sw.Elapsed.TotalSeconds,2))s" 'DONE'
  $controls['DownloadBtn'].IsEnabled = $true
  if ($ErroredCount -eq 0) {
    $notificationPath = Join-Path $PSScriptRoot 'notification.wav'
    Start-NotificationSound -Path $notificationPath -Volume $NotificationVolume
    Start-AutoCloseCountdown -Seconds 15
  }
}

# Event wiring
$controls['BrowseBtn'].Add_Click({ Select-Folder })
$BrowserComboBox.Add_SelectionChanged({ Update-BrowserProfiles })
$CookiesFromBrowserCheckBox.Add_Click({ Update-BrowserControls })
$controls['AddBtn'].Add_Click({
    $userInput = [Microsoft.VisualBasic.Interaction]::InputBox('Enter URL(s) (one per line)', 'Add URLs')
    Add-UrlsFromText -Text $userInput
  })
$controls['PasteBtn'].Add_Click({
    if ([System.Windows.Clipboard]::ContainsText()) {
      Add-UrlsFromText -Text ([System.Windows.Clipboard]::GetText())
    }
  })
$controls['RemoveBtn'].Add_Click({
    $sel = @($UrlListBox.SelectedItems | ForEach-Object { $_ })
    foreach ($s in $sel) { [void]$script:UrlItems.Remove($s) }
    Refresh-UrlList
    if ($sel) { Add-Log "Removed $($sel.Count) item(s)." }
  })
$controls['ClearBtn'].Add_Click({
    $script:UrlItems.Clear()
    Refresh-UrlList
    Add-Log 'Cleared URL list.'
  })
$StatusFilterComboBox.Add_SelectionChanged({ Refresh-UrlList })
$controls['DownloadBtn'].Add_Click({ Invoke-Downloads })
$controls['CancelCountdownBtn'].Add_Click({
    $script:AutoCloseTimer.Stop()
    $controls['CountdownLabel'].Text = 'Automatic close cancelled.'
    $controls['CancelCountdownBtn'].Visibility = [System.Windows.Visibility]::Collapsed
  })
$controls['CopyLogBtn'].Add_Click({ [System.Windows.Clipboard]::SetText($LogBox.Text); Add-Log 'Log copied to clipboard.' })

# Drag & Drop support
$UrlListBox.Add_PreviewDragOver({
    if ($_.Data.GetDataPresent([Windows.DataFormats]::Text)) { $_.Effects = 'Copy' }
    $_.Handled = $true
  })
$UrlListBox.Add_Drop({
    if ($_.Data.GetDataPresent([Windows.DataFormats]::Text)) {
      $data = $_.Data.GetData([Windows.DataFormats]::Text)
      Add-UrlsFromText -Text $data
    }
  })

if ($destination) { $DestPathBox.Text = $destination }
if ($url) { Add-UrlsFromText -Text $url }
if ($PSBoundParameters.ContainsKey('TotalCount')) {
  $TotalItemsBox.Text = $TotalCount.ToString()
}
Update-BrowserProfiles
Set-ConfiguredBrowser
Update-BrowserControls

$Window.add_Closing({
    $script:AutoCloseTimer.Stop()
    if ($script:NotificationPlayer) {
      $script:NotificationPlayer.Close()
    }
    [Environment]::Exit(0)
  })

Add-Log 'Ready.'

$null = Show-WpfFormOnMonitor $Window 0 $true
