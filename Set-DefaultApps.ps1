<#
.SYNOPSIS
  Sets default apps for many file types on Windows 11 by driving the Settings app.
.DESCRIPTION
  Uses UI Automation (the accessibility API) to operate Settings > Apps > Default apps.
  Windows itself saves each default, so nothing is written to protected registry keys.
  Every change is verified, and the run stops at the first failure.
  Leave the mouse and keyboard alone while it runs.
.PARAMETER App
  App name exactly as the Windows app picker shows it. Use -ListApps to find it.
.PARAMETER Extension
  One or more file types, such as .mkv or mkv.
.PARAMETER ConfigPath
  JSON file that maps app names to lists of file types.
.PARAMETER ListApps
  Shows the apps Windows offers for one file type, then closes the picker.
.PARAMETER BackupPath
  CSV file recording the previous defaults. Written before the first change.
.EXAMPLE
  .\Set-DefaultApps.ps1 -ListApps .mkv
.EXAMPLE
  .\Set-DefaultApps.ps1 -App 'Media Player' -Extension .mkv, .mp4 -WhatIf
.EXAMPLE
  .\Set-DefaultApps.ps1 -ConfigPath .\examples\defaults.json
#>
#Requires -Version 5.1
[CmdletBinding(DefaultParameterSetName = 'Config', SupportsShouldProcess)]
param(
    [Parameter(Mandatory, ParameterSetName = 'Single')][string]$App,
    [Parameter(Mandatory, ParameterSetName = 'Single')][string[]]$Extension,
    [Parameter(Mandatory, ParameterSetName = 'Config')][string]$ConfigPath,
    [Parameter(Mandatory, ParameterSetName = 'List')][string]$ListApps,
    [Parameter(ParameterSetName = 'Single')][Parameter(ParameterSetName = 'Config')]
    [string]$BackupPath = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) "default-apps-backup_$(Get-Date -Format yyyy-MM-dd_HHmmss).csv")
)
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
if (-not ('WinDefaultApps.Assoc' -as [type])) {
    Add-Type -TypeDefinition @'
using System.Text;
using System.Runtime.InteropServices;
namespace WinDefaultApps {
    public static class Assoc {
        [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
        static extern int AssocQueryString(int flags, int str, string assoc, string extra, StringBuilder output, ref int length);
        public static string Query(string extension, int str) {
            int length = 1024;
            var output = new StringBuilder(length);
            return AssocQueryString(0, str, extension, null, output, ref length) == 0 ? output.ToString() : "";
        }
    }
}
'@
}

$AE = [Windows.Automation.AutomationElement]
$ControlType = [Windows.Automation.ControlType]
$Invoke = [Windows.Automation.InvokePattern]::Pattern
$Walker = [Windows.Automation.TreeWalker]::RawViewWalker

function Get-AppName([string]$Ext) { [WinDefaultApps.Assoc]::Query($Ext, 4) }   # ASSOCSTR_FRIENDLYAPPNAME
function Get-ProgId([string]$Ext) { [WinDefaultApps.Assoc]::Query($Ext, 20) }   # ASSOCSTR_PROGID

function ConvertTo-Extension([string]$Text) {
    $ext = '.' + $Text.Trim().TrimStart('.').ToLowerInvariant()
    if ($ext -notmatch '^\.[^\s\\/:*?"<>|,]+$') { throw "Not a valid file type: '$Text'" }
    $ext
}

function Find-All($Root, $Property, $Value) {
    $Root.FindAll('Descendants', (New-Object Windows.Automation.PropertyCondition($Property, $Value)))
}

function Wait-Until([scriptblock]$Condition, [int]$Seconds = 6) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        # The UI tree changes while it is being read, so a vanished element just means "try again".
        try { $result = & $Condition } catch { $result = $null }
        if ($result) { return $result }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
}

function Get-Subtree($Element, [int]$Depth = 0) {
    if ($Depth -gt 14) { return }
    $Element
    $child = $Walker.GetFirstChild($Element)
    while ($child) {
        Get-Subtree $child ($Depth + 1)
        $child = $Walker.GetNextSibling($child)
    }
}

# Finds the type search box on the main Default apps page.
function Get-SearchBox {
    $condition = New-Object Windows.Automation.PropertyCondition($AE::ClassNameProperty, 'ApplicationFrameWindow')
    foreach ($window in $AE::RootElement.FindAll('Children', $condition)) {
        foreach ($group in (Find-All $window $AE::AutomationIdProperty 'SearchBox')) {
            foreach ($box in (Find-All $group $AE::AutomationIdProperty 'TextBox')) {
                return [pscustomobject]@{ Window = $window; Box = $box }
            }
        }
    }
}

# The picker is a separate OpenWith.exe window that normal window searches miss,
# so it is reached through the element that has keyboard focus.
function Get-Picker([string]$Ext) {
    $node = $AE::FocusedElement
    if (-not $node -or (Get-Process -Id $node.Current.ProcessId).ProcessName -ne 'OpenWith') { return }
    while ($node -and $node.Current.ClassName -ne 'InputSiteWindowClass') { $node = $Walker.GetParent($node) }
    if (-not $node) { return }
    $all = @(Get-Subtree $node)
    $header = $all | Where-Object { $_.Current.AutomationId -eq 'HeaderTextBlock' } | Select-Object -First 1
    $button = $all | Where-Object { $_.Current.AutomationId -eq 'OpenWith_SingleButton' } | Select-Object -First 1
    $pattern = '(^|[^\w.])' + [regex]::Escape($Ext) + '($|[^\w.])'
    if (-not $header -or -not $button -or $header.Current.Name -notmatch $pattern) { return }
    $apps = @($all | Where-Object { $_.Current.ControlType -eq $ControlType::ListItem })
    if ($apps) { [pscustomobject]@{ Root = $node; Apps = $apps; Button = $button } }
}

function Close-Picker($Picker) {
    $node = $Picker.Root
    while ($node) {
        $pattern = $null
        if ($node.TryGetCurrentPattern([Windows.Automation.WindowPattern]::Pattern, [ref]$pattern)) { $pattern.Close(); return }
        $node = $Walker.GetParent($node)
    }
}

function Open-Picker([string]$Ext) {
    $page = try { Get-SearchBox } catch { $null }
    if (-not $page) {
        Start-Process 'ms-settings:defaultapps'
        $page = Wait-Until { Get-SearchBox } 15
    }
    if (-not $page) { throw 'The Default apps page did not open, or its layout is not supported.' }
    $page.Box.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Ext)
    $row = Wait-Until {
        Find-All $page.Window $AE::AutomationIdProperty 'EntityItemButton' |
            Where-Object { $_.Current.Name.StartsWith("$Ext,", 'OrdinalIgnoreCase') } | Select-Object -First 1
    }
    if (-not $row) { throw "Settings does not offer $Ext." }
    $row.GetCurrentPattern($Invoke).Invoke()
    $picker = Wait-Until { Get-Picker $Ext }
    if (-not $picker) { throw "The app picker for $Ext did not appear, or lost focus." }
    $picker
}

function Set-DefaultApp([string]$Ext, [string]$Name) {
    $picker = Open-Picker $Ext
    $saved = $false
    try {
        # Windows appends a suffix such as ", new" to recently installed apps.
        $match = @($picker.Apps | Where-Object { $_.Current.Name -eq $Name })
        if (-not $match) { $match = @($picker.Apps | Where-Object { $_.Current.Name.StartsWith("$Name, ", 'OrdinalIgnoreCase') }) }
        if ($match.Count -ne 1) {
            throw "'$Name' matches $($match.Count) apps for $Ext. Offered: $(($picker.Apps | ForEach-Object { $_.Current.Name }) -join '; ')"
        }
        $selection = $match[0].GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern)
        $selection.Select()
        if (-not (Wait-Until { $selection.Current.IsSelected -and $picker.Button.Current.IsEnabled } 3)) { throw "Could not select '$Name' for $Ext." }
        $picker.Button.GetCurrentPattern($Invoke).Invoke()
        $saved = $true
    } finally {
        if (-not $saved) { try { Close-Picker $picker } catch { Write-Warning 'Please close the app picker by hand.' } }
    }
    if (-not (Wait-Until { (Get-AppName $Ext) -eq $Name })) { throw "$Ext still opens with '$(Get-AppName $Ext)' instead of '$Name'." }
}

if ($PSCmdlet.ParameterSetName -eq 'List') {
    $picker = Open-Picker (ConvertTo-Extension $ListApps)
    try { $picker.Apps | ForEach-Object { $_.Current.Name } } finally { Close-Picker $picker }
    return
}

$plan = @(
    if ($PSCmdlet.ParameterSetName -eq 'Config') {
        $config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($entry in $config.PSObject.Properties) {
            foreach ($item in $entry.Value) { [pscustomobject]@{ Extension = ConvertTo-Extension $item; App = $entry.Name } }
        }
    } else {
        foreach ($item in $Extension) { [pscustomobject]@{ Extension = ConvertTo-Extension $item; App = $App } }
    }
)
$duplicates = @($plan | Group-Object Extension | Where-Object { $_.Count -gt 1 })
if ($duplicates) { throw "Listed more than once: $($duplicates.Name -join ', ')" }

$backedUp = $false
foreach ($item in $plan) {
    $before = Get-AppName $item.Extension
    $status = 'Unchanged'
    if ($before -ne $item.App) {
        $status = 'Skipped'
        if ($PSCmdlet.ShouldProcess($item.Extension, "Change default from '$before' to '$($item.App)'")) {
            if (-not $backedUp) {
                $plan | Select-Object Extension, @{ n = 'App'; e = { Get-AppName $_.Extension } }, @{ n = 'ProgId'; e = { Get-ProgId $_.Extension } } |
                    Export-Csv -LiteralPath $BackupPath -NoTypeInformation -Encoding UTF8
                Write-Verbose "Previous defaults saved to $BackupPath"
                $backedUp = $true
            }
            Set-DefaultApp $item.Extension $item.App
            $status = 'Changed'
        }
    }
    [pscustomobject]@{ Extension = $item.Extension; Before = $before; After = Get-AppName $item.Extension; Status = $status }
}
