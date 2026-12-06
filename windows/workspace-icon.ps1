param([Parameter(Mandatory)][long]$WindowHandle)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Drawing

function Write-AppDetails([string]$Name, [string]$Icon) {
    if ([string]::IsNullOrWhiteSpace($Name)) { $Name = $null } else { $Name = $Name.Trim() }
    if (-not $Icon) { $Icon = $null }
    [ordered]@{ name = $Name; icon = $Icon } | ConvertTo-Json -Compress
}

function ConvertTo-PngBase64([System.Drawing.Image]$Picture) {
    $memory = [System.IO.MemoryStream]::new()
    try {
        $Picture.Save($memory, [System.Drawing.Imaging.ImageFormat]::Png)
        [Convert]::ToBase64String($memory.ToArray())
    }
    finally {
        $memory.Dispose()
    }
}

function Get-OpaqueBounds([System.Drawing.Bitmap]$Picture) {
    $left = $Picture.Width
    $top = $Picture.Height
    $right = -1
    $bottom = -1
    for ($y = 0; $y -lt $Picture.Height; $y++) {
        for ($x = 0; $x -lt $Picture.Width; $x++) {
            if ($Picture.GetPixel($x, $y).A -gt 0) {
                if ($x -lt $left) { $left = $x }
                if ($x -gt $right) { $right = $x }
                if ($y -lt $top) { $top = $y }
                if ($y -gt $bottom) { $bottom = $y }
            }
        }
    }
    if ($right -lt 0) { return $null }
    $side = [Math]::Max($right - $left, $bottom - $top) + 1
    $x0 = [Math]::Max(0, [Math]::Min($Picture.Width - $side, [int](($left + $right + 1 - $side) / 2)))
    $y0 = [Math]::Max(0, [Math]::Min($Picture.Height - $side, [int](($top + $bottom + 1 - $side) / 2)))
    [System.Drawing.Rectangle]::new($x0, $y0, [Math]::Min($side, $Picture.Width), [Math]::Min($side, $Picture.Height))
}

$processId = [Windows.Automation.AutomationElement]::FromHandle([IntPtr]$WindowHandle).Current.ProcessId
$exePath = (Get-Process -Id $processId).Path
if (-not $exePath) {
    Write-AppDetails $null $null
    return
}

$package = Get-AppxPackage -PackageTypeFilter Main | Where-Object { $_.InstallLocation -and $exePath.StartsWith($_.InstallLocation.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1

$display = $null
if ($package) {
    $manifest = Get-AppxPackageManifest -Package $package
    $apps = @($manifest.Package.Applications.Application | Where-Object {
        $_.VisualElements -and $_.VisualElements.AppListEntry -ne 'none'
    })
    if ($apps.Count -gt 1) {
        $relativePath = $exePath.Substring($package.InstallLocation.TrimEnd('\').Length + 1)
        $apps = @($apps | Where-Object { $_.Executable -eq $relativePath })
    }
    if ($apps.Count -ne 1) {
        Write-AppDetails $null $null
        return
    }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $aumid = "$($package.PackageFamilyName)!$($apps[0].Id)"
    $display = [Windows.ApplicationModel.AppInfo,Windows.ApplicationModel,ContentType=WindowsRuntime]::GetFromAppUserModelId($aumid).DisplayInfo
    $name = $display.DisplayName
}
else {
    $version = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($exePath)
    $name = if ([string]::IsNullOrWhiteSpace($version.FileDescription)) { $version.ProductName } else { $version.FileDescription }
}

$iconPng = $null
$image = $null
$stream = $null
$icon = $null
try {
    if ($display) {
        $logo = $display.GetLogo([Windows.Foundation.Size]::new(32,32))
        $asTaskGeneric = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
        $asTask = $asTaskGeneric.MakeGenericMethod([Windows.Storage.Streams.IRandomAccessStreamWithContentType,Windows.Storage.Streams,ContentType=WindowsRuntime])
        $data = $asTask.Invoke($null, @($logo.OpenReadAsync())).GetAwaiter().GetResult()
        $stream = [System.IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($data)
        $logoImage = [System.Drawing.Bitmap]::FromStream($stream)
        $bounds = Get-OpaqueBounds $logoImage
        if ($bounds -and ($bounds.Width -lt $logoImage.Width -or $bounds.Height -lt $logoImage.Height)) {
            $image = $logoImage.Clone($bounds, $logoImage.PixelFormat)
            $logoImage.Dispose()
        }
        else {
            $image = $logoImage
        }
    }
    else {
        $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($exePath)
        if ($icon) { $image = $icon.ToBitmap() }
    }
    if ($image) { $iconPng = ConvertTo-PngBase64 $image }
}
catch {
    [Console]::Error.WriteLine($_.Exception.GetBaseException().Message)
}
finally {
    if ($image) { $image.Dispose() }
    if ($stream) { $stream.Dispose() }
    if ($icon) { $icon.Dispose() }
}

Write-AppDetails $name $iconPng
