param([Parameter(Mandatory)][long]$WindowHandle)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Drawing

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

$processId = [Windows.Automation.AutomationElement]::FromHandle([IntPtr]$WindowHandle).Current.ProcessId
$exePath = (Get-Process -Id $processId).Path
if (-not $exePath) { return }

$package = Get-AppxPackage -PackageTypeFilter Main | Where-Object { $_.InstallLocation -and $exePath.StartsWith($_.InstallLocation.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1

$image = $null
$stream = $null
$icon = $null
try {
    if ($package) {
        $manifest = Get-AppxPackageManifest -Package $package
        $apps = @($manifest.Package.Applications.Application | Where-Object {
            $_.VisualElements -and $_.VisualElements.AppListEntry -ne 'none'
        })
        if ($apps.Count -gt 1) {
            $relativePath = $exePath.Substring($package.InstallLocation.TrimEnd('\').Length + 1)
            $apps = @($apps | Where-Object { $_.Executable -eq $relativePath })
        }
        if ($apps.Count -ne 1) { return }
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $aumid = "$($package.PackageFamilyName)!$($apps[0].Id)"
        $logo = [Windows.ApplicationModel.AppInfo,Windows.ApplicationModel,ContentType=WindowsRuntime]::GetFromAppUserModelId($aumid).DisplayInfo.GetLogo([Windows.Foundation.Size]::new(32,32))
        $asTaskGeneric = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
        $asTask = $asTaskGeneric.MakeGenericMethod([Windows.Storage.Streams.IRandomAccessStreamWithContentType,Windows.Storage.Streams,ContentType=WindowsRuntime])
        $data = $asTask.Invoke($null, @($logo.OpenReadAsync())).GetAwaiter().GetResult()
        $stream = [System.IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($data)
        $image = [System.Drawing.Image]::FromStream($stream)
    }
    else {
        $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($exePath)
        if ($icon) { $image = $icon.ToBitmap() }
    }
    if ($image) { ConvertTo-PngBase64 $image }
}
finally {
    if ($image) { $image.Dispose() }
    if ($stream) { $stream.Dispose() }
    if ($icon) { $icon.Dispose() }
}
