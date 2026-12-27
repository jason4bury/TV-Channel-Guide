<#
.SYNOPSIS
    TV Channel Guide - Free UK TV listings for Freeview, Freesat and Sky channels: a channel grid, what's on now and next, search, favourites, reminders and printing.

.DESCRIPTION
    PowerShell/WPF tool for browsing UK TV listings.

    Freeview and Freesat listings come from the free Freeview-EPG project
    (https://github.com/dp247/Freeview-EPG, one XMLTV file rebuilt three times a day).
    Sky channels come from the guide on Sky's own website (not an official feed): only the
    Sky channels the user ticks are fetched, and if it stops working the guide says so and
    carries on with the Freeview listings. No account, key or payment is needed.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "TV Channel Guide v<version>\" release folders, their zips and
                                        "TV Channel Guide.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\TV Channel Guide

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "TV Channel Guide v<version>".
$script:AppName     = 'TV Channel Guide'
$script:AppVersion  = '1.03'
$script:Description = 'PowerShell/WPF tool for browsing UK TV listings'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/TV-Channel-Guide'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.TV-Channel-Guide'   # taskbar ID; the shortcut made by New-TVChannelGuideShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\TV Channel Guide v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Private tools: <project>\Data, beside Source\ and
       Builds\, so nothing is written to the unencrypted drive. Never inside Source\ (keeps
       personal data out of git) or a release folder (each version has its own, so data kept
       there would be left behind by the next version). #>
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    # Source\src\<script> or Builds\<App> v<x.yy>\<script>: <project> is two levels up.
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')   # an unpacked release zip somewhere else
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:RemindPath   = Join-Path $script:DataDir 'reminders.json'
$script:LogosDir     = Join-Path $script:DataDir 'Logos'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Web.Extensions, System.Xml.Linq

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen BitmapImage for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look          = 'Light'
        Window        = ''        # where the window was last: left,top,width,height,maximised
        Tab           = 'Guide'   # Guide or Now
        Show          = 'Mine'    # Mine, Fav or a kind of channel (Films, News ...)
        Zoom          = '5'       # grid width: pixels per minute
        RemindMinutes = '5'
        SearchDesc    = 'False'
        Region        = ''        # TV region for BBC One, ITV1 and Channel 4 ('' = not chosen yet: London's)
        RegionAsked   = 'False'   # the first-start region question has been shown
        Watch         = 'Freeview' # Freeview (Freeview/Freesat channels in Freeview order) or Sky (Sky's line-up and numbers)
        Hidden        = @()       # channels ticked to start with that were unticked
        Added         = @()       # channels unticked to start with (radio, regional, Sky ...) that were ticked
        Favourites    = @()
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                if ($s[$p.Name] -is [array]) { $s[$p.Name] = @($p.Value | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
                else { $s[$p.Name] = [string]$p.Value }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try {
        $script:Settings.Hidden = @($script:Hidden | Sort-Object)
        $script:Settings.Added = @($script:Added | Sort-Object)
        $script:Settings.Favourites = @($script:Favs | Sort-Object)
        ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    } catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

function New-KeySet([object[]]$Items) {
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($i in $Items) { if ($i) { [void]$set.Add([string]$i) } }
    return , $set
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows). Used from the next start.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
$script:Hidden = New-KeySet $script:Settings.Hidden
$script:Added  = New-KeySet $script:Settings.Added
$script:Favs   = New-KeySet $script:Settings.Favourites

# TV regions: the regional Freeview channels (Freeview-EPG ids) that belong to each one.
# Picking a region in Channels ticks these and unticks the other regions' versions.
$script:Regions = [ordered]@{
    'London'                         = 'BBCOneLondonHD', 'ITV1London', 'ITV1Plus1London', 'Channel4London', 'Channel4Plus1London'
    'South East (Kent and Sussex)'   = 'BBCOneSouthEast', 'ITV1MeridianE', 'ITV1Plus1Meridian', 'Channel4South', 'Channel4Plus1South'
    'South (Hampshire and Dorset)'   = 'BBCOneSouth', 'ITV1MeridianS', 'ITV1Plus1Meridian', 'Channel4South', 'Channel4Plus1South'
    'Thames Valley (Oxford)'         = 'BBCOneSouth', 'ITV1MeridianN', 'ITV1Plus1Meridian', 'Channel4South', 'Channel4Plus1South'
    'South West (Devon and Cornwall)' = 'BBCOneSouthWest', 'ITV1WestCountry', 'Channel4South', 'Channel4Plus1South'
    'West (Bristol and Somerset)'    = 'BBCOneWest', 'ITV1West', 'Channel4South', 'Channel4Plus1South'
    'East (Norfolk and Suffolk)'     = 'BBCOneEast', 'ITV1Anglia', 'Channel4South', 'Channel4Plus1South'
    'East (Cambridge and Northants)' = 'BBCOneEast', 'ITV1AngliaWest', 'Channel4South', 'Channel4Plus1South'
    'East Midlands'                  = 'BBCOneEastMidlands', 'ITV1CentralE', 'ITV1Plus1Midlands', 'Channel4Midlands'
    'West Midlands'                  = 'BBCOneWestMidlands', 'ITV1CentralW', 'ITV1Plus1Midlands', 'Channel4Midlands'
    'North West'                     = 'BBCOneNorthWest', 'ITV1Granada', 'ITV1Plus1Granada', 'Channel4North', 'Channel4Plus1North'
    'Yorkshire'                      = 'BBCOneYorkshire', 'ITV1YorkshireWest', 'Channel4North', 'Channel4Plus1North'
    'Lincolnshire and East Yorkshire' = 'BBCOneYorksLincs', 'ITV1YorkshireEast', 'Channel4North', 'Channel4Plus1North'
    'North East'                     = 'BBCOneNorthEastCumbria', 'ITV1TyneTees', 'Channel4North', 'Channel4Plus1North'
    'Cumbria and the Borders'        = 'BBCOneNorthEastCumbria', 'ITV1Border', 'Channel4North', 'Channel4Plus1North'
    'Wales'                          = 'BBCOneWalesHD', 'BBCTwoWales', 'ITV1Wales', 'S4C', 'Channel4South', 'Channel4Plus1South'
    'Scotland (Central)'             = 'BBCOneScotHD', 'BBCScotland', 'BBCAlba', 'STVCentral', 'STVCentralPlus1', 'Channel4Scotland', 'Channel4Plus1Scotland'
    'Scotland (North)'               = 'BBCOneScotHD', 'BBCScotland', 'BBCAlba', 'STVNorth', 'STVNorthPlus1', 'Channel4Scotland', 'Channel4Plus1Scotland'
    'Northern Ireland'               = 'BBCOneNorthernIreland', 'BBCTwoNorthernIreland', 'UTV', 'Channel4Ulster'
    'Channel Islands'                = 'BBCOneChannelIslands', 'Channel4South', 'Channel4Plus1South'
}
function ConvertTo-ChannelMatch([string]$Name) {
    <# A channel name boiled down for matching: "U&Dave HD" -> "uanddave", "E4 +1" -> "e4+1". #>
    $s = $Name.ToLowerInvariant() -replace '\s+hd$', '' -replace '&', 'and'
    return ($s -replace '[^a-z0-9+]', '')
}

# Freeview channel numbers (England, as listed in November 2026). The listings don't carry them,
# so they're matched by channel name; regional channels are handled in Get-FreeviewNumber.
$script:FreeviewNumbers = @{}
foreach ($pair in @(
        'BBC Two=2', 'BBC Two Wales=2', 'BBC Two NI=2', '5=5', 'Channel 5=5', 'ITV2=6', 'BBC Four=9', 'ITV3=10', 'Sky Mix=11', 'TLC=12', 'E4=13', 'Film4=14',
        'QVC=16', 'Quest=17', 'More4=18', 'U&Dave=19', 'Dave=19', 'U&Drama=20', 'Drama=20', '5USA=21', 'TJC=22', 'BBC Three=23', 'U&W=25', 'W=25', 'ITV4=26',
        'U&Yesterday=27', 'Yesterday=27', 'ITV Quiz=28', 'ITV2+1=29', 'E4+1=30', 'E4 Extra=31', '5Star=32', '5Drama=33', 'Great! TV=34', 'Sky Arts=36',
        'QVC2=37', 'QVC Beauty=37', '5+1=38', 'DMAX=39', 'Quest Red=40', 'Legend=41', 'Great! Action=42', 'Food Network=43', 'Really=44', 'Gemporia=45',
        '5Action=46', 'Film4+1=47', 'Challenge=48', '4seven=49', 'Great! Mystery=50', 'Ideal World=51', 'Great! Christmas=52', 'That''s TV=56',
        'U&Eden=57', 'ITV3+1=58', 'ITV4+1=59', 'U&Drama+1=60', 'Great! TV+1=61', 'Blaze=64', 'That''s TV 2=65', 'TBN UK=66', 'True Crime=67',
        'True Crime Xtra=68', 'Legend Xtra=69', 'Quest+1=70', 'Jewellery Maker=72', 'HobbyMaker=73', 'U&DaveJaVu=74', 'Rewind TV=81',
        'Talking Pictures TV=82', 'Together TV=83', 'PBS America=84', 'Shop on TV=89', 'Together TV+1=90', 'WildEarth=91', 'Blaze+1=92',
        'That''s Classics=93', 'High Street TV=95', 'TLC+1=99', 'CBBC=201', 'CBeebies=202', 'Pop=205', 'Tiny Pop=206', 'Pop Up=207',
        'Ketchup TV=208', 'Ketchup Too=209', 'BBC News=231', 'BBC Parliament=232', 'Sky News=233', 'GB News=236', 'Al Jazeera English=251',
        'Al Jazeera Arabic=252')) {
    $i = $pair.LastIndexOf('='); $script:FreeviewNumbers[(ConvertTo-ChannelMatch $pair.Substring(0, $i))] = [int]$pair.Substring($i + 1)
}

function Get-FreeviewNumber([Tvg.Channel]$C, [bool]$InRegion) {
    <# The channel's Freeview number, 10000 when it has none. Your region's versions get 1, 3, 4 ... #>
    $k = $C.Key; $r = $script:Settings.Region
    $wales = $r -eq 'Wales'; $scot = $r -like 'Scotland*'
    if ($k -match '^fv:(BBCOne|ITV1|STV|UTV|Channel4|BBCTwo(Wales|NorthernIreland)|S4C|BBCScotland|BBCAlba)') {
        if (-not $InRegion) { return 10000 }
        if ($k -match '^fv:BBCOne') { return 1 }
        if ($k -match '^fv:BBCTwo') { return 2 }
        if ($k -match '^fv:(ITV1Plus1|STV\w*Plus1)') { return 35 }
        if ($k -match '^fv:(ITV1|STV|UTV)') { return 3 }
        if ($k -match '^fv:Channel4Plus1') { return 15 }
        if ($k -match '^fv:Channel4') { if ($wales) { return 7 } else { return 4 } }
        if ($k -match '^fv:S4C') { return 4 }
        if ($k -match '^fv:BBCScotland') { return 9 }
        if ($k -match '^fv:BBCAlba') { return 7 }
    }
    $m = ConvertTo-ChannelMatch $C.Name
    $n = $script:FreeviewNumbers[$m]
    if ($null -eq $n) { return 10000 }
    # "E4 HD" next to "E4": the number belongs to the one Freeview carries, the plain one
    if ($C.Name -match '\sHD$' -and $script:PlainNames.Contains($m)) { return 10000 }
    if ($scot -and $n -eq 9) { return 24 }   # BBC Four moves to 24 in Scotland
    return $n
}

function Get-RegionKey([string]$Region) {
    <# The channel keys (fv:<id>.uk) for one region, or for every region when $Region is empty. #>
    $names = if ($Region) { , $Region } else { @($script:Regions.Keys) }
    $keys = New-KeySet @()
    foreach ($n in $names) { foreach ($id in @($script:Regions[$n])) { [void]$keys.Add("fv:$id.uk") } }
    return , $keys
}
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no theme setting in the registry: use the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:Palette = if ($script:Dark) {
    @{ Page = '#11141B'; Card = '#1A1E28'; Line = '#2D3343'; ScrollThumb = '#2D3343'; Ink = '#E6E9F0'; Soft = '#9AA2B5'; Accent = '#5B78F0'; AccentInk = '#FFFFFF'
       Field = '#10131A'; Hover = '#242A38'; Select = '#27345A'; Good = '#4CC38A'; Warn = '#F0B54A'; Bad = '#F25F5F'; Gold = '#F2C14E'; Band = '#151922'
       Now = '#1D2640'; LogoBack = '#E9ECF2' }
} else {
    @{ Page = '#F2F4F8'; Card = '#FFFFFF'; Line = '#D8DDE8'; ScrollThumb = '#80889A'; Ink = '#1B2030'; Soft = '#5A6378'; Accent = '#3451B2'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Hover = '#EEF1F9'; Select = '#D9E1F8'; Good = '#1E8A57'; Warn = '#A35C00'; Bad = '#D93636'; Gold = '#C98A00'; Band = '#E8EBF2'
       Now = '#E7EDFF'; LogoBack = '#FFFFFF' }
}
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { $b = $script:BrushConv.ConvertFromString($script:Palette[$Key]); $b.Freeze(); return $b }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('TvgDwm' -as [type])) { Add-Type -Namespace '' -Name 'TvgDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][TvgDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...). #>
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}

# The little x inside a type-in box empties it (any TextBox using the ClearBox style).
[Windows.EventManager]::RegisterClassHandler([Windows.Controls.TextBox], [Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [Windows.Controls.Button] -and $e.OriginalSource.Name -eq 'ClearX') { $s.Clear(); [void]$s.Focus(); $e.Handled = $true }
    })

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text boxes (ClearBox has
# its own clear button), tick boxes, drop-down lists, list rows and menus.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="8,5"/><Setter Property="Margin" Value="0,0,4,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,4,0,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" Background="Transparent" Padding="12,7" CornerRadius="4"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,4"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <!-- The date calendar, in the app's own look (Windows' one stays light in the dark look) -->
    <Style x:Key="CalNav" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Padding="8,5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalDay" TargetType="CalendarDayButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarDayButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="4" Margin="1" MinWidth="32" MinHeight="30">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/><Setter TargetName="T" Property="Opacity" Value="0.55"/></Trigger>
          <Trigger Property="IsToday" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="T" Property="Foreground" Value="{AccentInk}"/><Setter TargetName="T" Property="Opacity" Value="1"/></Trigger>
          <Trigger Property="IsBlackedOut" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.3"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalMonth" TargetType="CalendarButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Margin="2" MinWidth="54" MinHeight="44">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="HasSelectedDays" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalItem" TargetType="CalendarItem">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarItem">
        <ControlTemplate.Resources>
          <DataTemplate x:Key="{x:Static CalendarItem.DayTitleTemplateResourceKey}">
            <TextBlock Text="{Binding}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Center" Margin="0,4,0,4"/>
          </DataTemplate>
        </ControlTemplate.Resources>
        <Grid x:Name="PART_Root">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <Button x:Name="PART_PreviousButton" DockPanel.Dock="Left" Style="{StaticResource CalNav}" Content="&#xE76B;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_NextButton" DockPanel.Dock="Right" Style="{StaticResource CalNav}" Content="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_HeaderButton" Style="{StaticResource CalNav}" FontWeight="SemiBold"/>
            </DockPanel>
            <Grid>
            <Grid x:Name="PART_MonthView" Visibility="Visible">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            <Grid x:Name="PART_YearView" Visibility="Hidden">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            </Grid>
          </StackPanel>
          <Rectangle x:Name="PART_DisabledVisual" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Year">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Decade">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Calendar">
      <Setter Property="CalendarItemStyle" Value="{StaticResource CalItem}"/>
      <Setter Property="CalendarDayButtonStyle" Value="{StaticResource CalDay}"/>
      <Setter Property="CalendarButtonStyle" Value="{StaticResource CalMonth}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Calendar">
        <StackPanel x:Name="PART_Root" Margin="4"><CalendarItem x:Name="PART_CalendarItem" Style="{TemplateBinding CalendarItemStyle}"/></StackPanel>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ClearBox" TargetType="TextBox" BasedOn="{StaticResource {x:Type TextBox}}">
      <Setter Property="Height" Value="32"/><Setter Property="Padding" Value="8,0,30,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <Grid>
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
            <Button x:Name="ClearX" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Top"
                    Margin="0,4,4,0" Width="22" Height="22" Padding="0" Cursor="Hand" ToolTip="Clear" Focusable="False">
              <Button.Template><ControlTemplate TargetType="Button">
                <Border x:Name="C" Background="Transparent" CornerRadius="4"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="C" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
              </ControlTemplate></Button.Template>
            </Button>
          </Grid>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="Text" Value=""><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsReadOnly" Value="True"><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
'@
# Extra shared styles: tool tips in the app's look, the favourite star and the tab strips.
$script:Styles += @'
    <Style TargetType="ToolTip">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="HasDropShadow" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToolTip">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="10,7" MaxWidth="440">
          <ContentPresenter><ContentPresenter.Resources><Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/></Style></ContentPresenter.Resources></ContentPresenter>
        </Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Star" TargetType="ToggleButton">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="6" Padding="9,6">
          <TextBlock x:Name="T" Text="&#xE734;" FontFamily="Segoe MDL2 Assets" FontSize="16" Foreground="{Soft}" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsChecked" Value="True"><Setter TargetName="T" Property="Text" Value="&#xE735;"/><Setter TargetName="T" Property="Foreground" Value="{Gold}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="TabStrip" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="FontSize" Value="15"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="P" Background="Transparent" CornerRadius="6" Padding="10,5,10,3" Margin="0,0,6,0">
          <StackPanel>
            <ContentPresenter Margin="0,0,0,4"/>
            <Border x:Name="U" Height="3" CornerRadius="2" Background="Transparent"/>
          </StackPanel>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter Property="FontWeight" Value="SemiBold"/><Setter TargetName="U" Property="Background" Value="{Accent}"/><Setter TargetName="P" Property="Background" Value="{Card}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Chip" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="P" Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="15" Padding="12,4" Margin="0,0,6,0">
          <ContentPresenter/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="P" Property="Background" Value="{Accent}"/><Setter TargetName="P" Property="BorderBrush" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="FontWeight" Value="SemiBold"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Cell" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="6" Padding="10,6"><ContentPresenter HorizontalAlignment="Stretch" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Bar" TargetType="ProgressBar">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid><Border x:Name="PART_Track" Background="{Band}" CornerRadius="1.5"/><Border x:Name="PART_Indicator" Background="{Accent}" CornerRadius="1.5" HorizontalAlignment="Left"/></Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="500" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <TextBox x:Name="MsgInput" Style="{StaticResource ClearBox}" Height="34" Margin="0,12,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}

function Read-AppText {
    <# Asks for a line of text. Returns it, or $null when cancelled. #>
    param([string]$Text, [string]$Title = $script:AppName, [string]$Value = '', [string]$YesText = 'OK', [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $box = $w.FindName('MsgInput'); $box.Visibility = 'Visible'; $box.Text = $Value
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText; $no.Content = 'Cancel'
    $script:MsgAnswer = $null
    $yes.Add_Click({ $script:MsgAnswer = $box.Text; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    $w.Add_ContentRendered({ $box.Focus(); $box.SelectAll() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

function New-MenuResource([Windows.FrameworkElement]$Anchor) {
    <# A pop-up menu isn't inside the window, so it gets the window's styles this way. #>
    $rd = New-Object Windows.ResourceDictionary
    $win = [Windows.Window]::GetWindow($Anchor)
    if ($win) { $rd.MergedDictionaries.Add($win.Resources) }
    return $rd
}

function Show-MenuOn([Windows.Controls.Button]$Button, [object[]]$Items) {
    <# A small menu under a button: pairs of 'Text', { action }. #>
    $menu = New-Object Windows.Controls.ContextMenu
    $menu.Resources = New-MenuResource $Button
    for ($i = 0; $i -lt $Items.Count; $i += 2) {
        $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $Items[$i]; $mi.Tag = $Items[$i + 1]
        $mi.Add_Click({ $a = $this.Tag; Invoke-Safely { & $a } })
        [void]$menu.Items.Add($mi)
    }
    $menu.PlacementTarget = $Button; $menu.Placement = 'Bottom'
    $menu.IsOpen = $true
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="460">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutSources" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'TV-Channel-Guide.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutSources').Text      = 'Listings: Freeview and Freesat from the free Freeview-EPG project (github.com/dp247/Freeview-EPG); Sky channels from the guide on Sky''s website. Listings belong to the broadcasters and are for personal use.'
    $w.FindName('AboutData').Text         = "Settings, reminders and downloaded listings: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
TV Channel Guide shows free UK TV listings for the next week: a grid of channels and times, what's on now and next, a search, favourite channels, reminders, and listings to print.
## Where the listings come from
- Freeview and Freesat channels come from Freeview-EPG, a free project on GitHub that rebuilds its listings three times a day (around 290 TV channels and radio stations, a week ahead). The guide downloads them when you start it if your copy is more than eight hours old, and keeps them, so it opens straight away next time and still works without the internet with what it has.
- Sky channels (Sky Atlantic, Sky Sports, Sky Cinema and the rest) come from the guide on Sky's own website. That isn't an official feed and could change one day; if it stops working, the guide says so and carries on with the Freeview and Freesat listings. Only the Sky channels you tick are fetched.
Refresh gets everything again now. No account, key or payment is needed.

=== The guide
## The grid
Channels run down the left and times across the top; the red line is now.
- Scroll with the mouse wheel (hold Shift to go across), drag the grid with the mouse, or use the scroll bars and the arrow keys.
- The day buttons jump to the same time on another day, Now comes back to the present, Time... jumps to a time of day, and the - and + buttons make the grid narrower or wider.
- Click a programme to see what it's about on the right. A programme that's on now has a bar showing how far through it is; a bell means a reminder is set.
## Now and next
Every channel with what's on now (and how long is left) and what's on next. Click either one to see more. It keeps itself up to date.
## Search
- Type in the find box to find programmes in the next week on the channels in your guide; tick "Search what they're about too" to look in the descriptions as well. Clear empties the box.
- Other showings (beside a programme) searches for its title, and Show in the guide jumps to the programme in the grid (a reminder's pop-up has the same button).

=== Channels
## Your TV and region
The first time it starts, the guide asks how you watch (Freeview or Freesat, or Sky) and your TV region; the Your TV button at the top changes them any time (Your region in Channels... changes the region too).
- On Freeview the channels come in Freeview's order and numbers; on Sky they come in Sky's order and numbers, and the Sky tab in Channels... adds Sky's own channels.
- Your region gives you your local BBC One, ITV1 (STV in Scotland, UTV in Northern Ireland) and Channel 4, with S4C and BBC Two Wales in Wales and BBC Scotland and BBC ALBA in Scotland; until you choose, it shows London's. You can still tick another region's channel as well.
## Choosing channels
- Channels... lists every channel. Tick the ones you want in the guide and untick the rest; Tick all of these and Untick all of these do every channel the list is showing.
- Radio, shopping and Irish channels start unticked.
- The Sky tab lists the Sky channels that aren't on Freeview or Freesat.
## Favourites
- The star makes a channel a favourite: in the Channels window, or the star beside a channel's name in the guide (it shows when the mouse is over the name). Click it again to take it off.
- Favourites come first in My channels.
- Show picks My channels, Favourites, or one kind of channel such as Films, Sport or News.

=== Reminders and printing
## Reminders
- Remind me... sets a reminder for one showing, or for every showing of a programme on that channel.
- A reminder pops up a few minutes before the programme starts (the Reminders tab sets how many) while TV Channel Guide is open, even when it's minimised.
- The Reminders tab lists them; Remove takes one off, and Don't remind me (beside a programme) does the same.
## Printing
- Print... prints a day's listings for your favourites or the channels in your guide, for the whole day or from the morning, afternoon or evening, in two columns, with or without what each programme is about.
- Save as a web page... makes the same listing as a page you can keep, print later or send.

=== More
## Look
The Look button switches between Light, Dark and the same as Windows, from the next start.
## Where your settings are kept
Everything is kept in %APPDATA%\TV Channel Guide on this PC: settings.json (channels, favourites and the window), reminders.json, the downloaded listings in Listings and the channel logos in Logos. About shows the full path.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region CORE
# ---------------------------------------------------------------------------
#  Listings, the background download and the channel grid (C#, so a week of
#  48,000 programmes reads in under a second and the grid scrolls smoothly).
# ---------------------------------------------------------------------------
if (-not ('Tvg.GuideView' -as [type])) {
    $refs = @([Windows.Media.ImageSource].Assembly.Location, [Windows.DependencyObject].Assembly.Location, [System.Xaml.XamlReader].Assembly.Location,
              [Windows.FrameworkElement].Assembly.Location, [System.Web.Script.Serialization.JavaScriptSerializer].Assembly.Location,
              [System.Xml.XmlReader].Assembly.Location, [System.Xml.Linq.XElement].Assembly.Location, [System.Linq.Enumerable].Assembly.Location)
    Add-Type -ReferencedAssemblies $refs -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Xml;
using System.Xml.Linq;

namespace Tvg {

/// <summary>One programme on one channel. Times are local.</summary>
public class Prog {
    public Channel Channel { get; set; }
    public DateTime Start { get; set; }
    public DateTime Stop { get; set; }
    public string Title { get; set; }
    public string Sub { get; set; }
    public string Desc { get; set; }
    public string Episode { get; set; }
    public string Image { get; set; }
    public string Rating { get; set; }
    public string Category { get; set; }
    public bool IsNew { get; set; }
    public bool Premiere { get; set; }
    public bool Subtitles { get; set; }
    public bool AudioDesc { get; set; }
    public bool Remind { get; set; }
    public string SearchText;
    public string SearchAll;

    public string ChannelName { get { return Channel == null ? "" : Channel.Name; } }
    public string StartKey { get { return Start.ToString("yyyy-MM-ddTHH:mm", CultureInfo.InvariantCulture); } }
    public string Key { get { return (Channel == null ? "" : Channel.Key) + "|" + StartKey; } }
    public string TimeText { get { return Start.ToString("HH:mm") + " - " + Stop.ToString("HH:mm"); } }
    public string DayText { get { return Listings.DayName(Start); } }
    public string WhenText { get { return Listings.DayName(Start) + ", " + Start.ToString("HH:mm") + " to " + Stop.ToString("HH:mm") + "  (" + Listings.Length(Stop - Start) + ")"; } }
    public string FullTitle { get { return string.IsNullOrEmpty(Sub) ? Title : Title + ": " + Sub; } }
    public bool OnNow { get { DateTime n = DateTime.Now; return Start <= n && n < Stop; } }
    public double DonePercent {
        get {
            DateTime n = DateTime.Now;
            if (n <= Start) return 0; if (n >= Stop) return 100;
            return (n - Start).TotalMinutes * 100.0 / Math.Max(1, (Stop - Start).TotalMinutes);
        }
    }
    public string LeftText {
        get {
            DateTime n = DateTime.Now;
            if (n < Start) return "starts in " + Listings.Length(Start - n);
            if (n >= Stop) return "finished";
            return Listings.Length(Stop - n) + " left";
        }
    }
    public string ShortDesc { get { return Listings.Cut(Desc, 160); } }
    public string Facts {
        get {
            var f = new List<string>();
            if (!string.IsNullOrEmpty(Episode)) f.Add(Episode);
            if (IsNew) f.Add("New"); else if (Premiere) f.Add("Premiere");
            if (!string.IsNullOrEmpty(Category)) f.Add(Category);
            if (!string.IsNullOrEmpty(Rating)) f.Add("Rated " + Rating);
            if (Subtitles) f.Add("Subtitles");
            if (AudioDesc) f.Add("Audio description");
            return string.Join("  ·  ", f);
        }
    }
}

/// <summary>A channel and its programmes, sorted by start time.</summary>
public class Channel {
    public string Key { get; set; }      // fv:<xmltv id> or sky:<service id>
    public string Id { get; set; }
    public string Name { get; set; }
    public string Source { get; set; }   // Freeview or Sky
    public string Group { get; set; }
    public int Number { get; set; }      // channel number (Freeview or Sky, as watched), used for the order; 10000 when unknown
    public string NumText { get; set; }  // "Freeview 1", "Sky 101" or null
    public string SkySid { get; set; }
    public string LogoUrl { get; set; }
    public bool DefaultShown { get; set; }
    public bool Shown { get; set; }
    public bool Favourite { get; set; }
    public ImageSource Logo { get; set; }
    readonly List<Prog> progs = new List<Prog>();
    public List<Prog> Progs { get { return progs; } }
    public bool HasListings { get { return progs.Count > 0; } }
    public string Info {
        get {
            string s = Group + "  ·  " + (Source == "Sky" ? "Sky only" : "Freeview and Freesat");
            if (!string.IsNullOrEmpty(NumText)) s += "  ·  " + NumText;
            return s;
        }
    }

    public void Tidy() {
        progs.Sort((a, b) => a.Start.CompareTo(b.Start));
        for (int i = progs.Count - 1; i > 0; i--) if (progs[i].Start == progs[i - 1].Start) progs.RemoveAt(i);
        for (int i = 0; i < progs.Count - 1; i++) if (progs[i].Stop > progs[i + 1].Start || progs[i].Stop <= progs[i].Start) progs[i].Stop = progs[i + 1].Start;
        progs.RemoveAll(p => p.Stop <= p.Start);
    }
    /// <summary>The first programme that hasn't finished by t.</summary>
    public int IndexAt(DateTime t) {
        int lo = 0, hi = progs.Count;
        while (lo < hi) { int mid = (lo + hi) / 2; if (progs[mid].Stop <= t) lo = mid + 1; else hi = mid; }
        return lo;
    }
    public Prog At(DateTime t) { int i = IndexAt(t); return (i < progs.Count && progs[i].Start <= t) ? progs[i] : null; }
    public Prog NextAfter(DateTime t) { int i = IndexAt(t); if (i < progs.Count && progs[i].Start <= t) i++; return i < progs.Count ? progs[i] : null; }
}

/// <summary>A row in the Channels window (changes are only kept when Save is pressed).</summary>
public class PickRow : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    void Notify(string n) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }
    public Channel Channel { get; set; }
    public string Key { get { return Channel.Key; } }
    public string Name { get { return Channel.Name; } }
    public string Info { get { return Channel.Info; } }
    public string Group { get { return Channel.Group; } }
    public ImageSource Logo { get { return Channel.Logo; } }
    bool shown, fav;
    public bool Shown { get { return shown; } set { if (shown != value) { shown = value; Notify("Shown"); } } }
    public bool Favourite { get { return fav; } set { if (fav != value) { fav = value; Notify("Favourite"); } } }
}

public class SkyService { public string Sid; public string Name; public int Number; public string Group; public bool Adult; }

public static class Listings {
    public const string FreeviewUrl = "https://raw.githubusercontent.com/dp247/Freeview-EPG/master/epg.xml";
    public const string ChannelsUrl = "https://raw.githubusercontent.com/dp247/Freeview-EPG/master/channels.json";
    public const string SkyServicesUrl = "https://awk.epgsky.com/hawk/linear/services/4101/1";
    public const string SkyScheduleUrl = "https://awk.epgsky.com/hawk/linear/schedule/{0}/{1}";
    public static readonly CultureInfo UK = CultureInfo.GetCultureInfo("en-GB");
    public static readonly string[] GroupOrder = { "Entertainment", "Films", "Sport", "News", "Documentaries and more", "Kids", "Radio", "Shopping", "Ireland" };

    public static string DayName(DateTime t) {
        DateTime d = t.Date, today = DateTime.Today;
        if (d == today) return "Today";
        if (d == today.AddDays(1)) return "Tomorrow";
        if (d == today.AddDays(-1)) return "Yesterday";
        return t.ToString("ddd d MMM", UK);
    }
    public static string Length(TimeSpan s) {
        int m = (int)Math.Round(s.TotalMinutes);
        if (m < 60) return m + " min";
        int h = m / 60, r = m % 60;
        return h + " hr" + (r > 0 ? " " + r + " min" : "");
    }
    public static string Cut(string s, int n) {
        if (string.IsNullOrEmpty(s) || s.Length <= n) return s ?? "";
        int sp = s.LastIndexOf(' ', n);
        return s.Substring(0, sp > n / 2 ? sp : n) + "...";
    }

    static DateTime ParseXmltvTime(string s) {
        // "20261201220000 +0000"
        if (string.IsNullOrEmpty(s) || s.Length < 14) return DateTime.MinValue;
        DateTime dt = DateTime.ParseExact(s.Substring(0, 14), "yyyyMMddHHmmss", CultureInfo.InvariantCulture);
        TimeSpan off = TimeSpan.Zero;
        string z = s.Length > 15 ? s.Substring(15).Trim() : "";
        if (z.Length == 5 && (z[0] == '+' || z[0] == '-')) {
            off = new TimeSpan(int.Parse(z.Substring(1, 2)), int.Parse(z.Substring(3, 2)), 0);
            if (z[0] == '-') off = off.Negate();
        }
        return new DateTimeOffset(dt, off).LocalDateTime;
    }

    /// <summary>Tidies Sky-style titles: "New: ", titles cut off with "..." that carry on in the
    /// description, and titles ending in ":" whose episode name starts the description.</summary>
    public static void Clean(Prog p) {
        string t = (p.Title ?? "").Trim(), d = (p.Desc ?? "").Trim();
        if (t.StartsWith("New: ", StringComparison.OrdinalIgnoreCase)) { p.IsNew = true; t = t.Substring(5).Trim(); }
        if (t.EndsWith("...") && d.StartsWith("...")) {
            string rest = d.Substring(3);
            int colon = rest.IndexOf(": ");
            if (colon > 0 && colon < 80) { t = t.Substring(0, t.Length - 3).TrimEnd() + " " + rest.Substring(0, colon); d = rest.Substring(colon + 2); }
        }
        if (t.EndsWith(":")) {
            t = t.TrimEnd(':').Trim();
            int colon = d.IndexOf(": ");
            if (colon > 0 && colon < 80 && string.IsNullOrEmpty(p.Sub)) { p.Sub = d.Substring(0, colon); d = d.Substring(colon + 2); }
        }
        if (t.Length == 0) t = "(no title)";
        p.Title = t; p.Desc = d;
        p.SearchText = (t + " " + (p.Sub ?? "")).ToLowerInvariant();
        p.SearchAll = p.SearchText + " " + d.ToLowerInvariant();
    }

    static string EpisodeText(int season, int episode) {
        if (season > 0 && episode > 0) return "Series " + season + ", episode " + episode;
        if (episode > 0) return "Episode " + episode;
        if (season > 0) return "Series " + season;
        return null;
    }

    public static List<Channel> ParseXmltv(string path) {
        var list = new List<Channel>();
        var byId = new Dictionary<string, Channel>();
        var settings = new XmlReaderSettings();
        settings.DtdProcessing = DtdProcessing.Ignore;
        settings.IgnoreWhitespace = true;
        using (XmlReader r = XmlReader.Create(path, settings)) {
            r.MoveToContent();
            r.Read();
            while (!r.EOF) {
                if (r.NodeType != XmlNodeType.Element) { r.Read(); continue; }
                if (r.Name != "channel" && r.Name != "programme") { r.Skip(); continue; }
                XElement el = (XElement)XNode.ReadFrom(r);
                if (el.Name == "channel") {
                    var c = new Channel();
                    c.Id = (string)el.Attribute("id") ?? "";
                    c.Key = "fv:" + c.Id;
                    c.Source = "Freeview";
                    c.Name = ((string)el.Element("display-name") ?? c.Id).Trim();
                    XElement icon = el.Element("icon");
                    if (icon != null) c.LogoUrl = (string)icon.Attribute("src");
                    c.Number = 10000;
                    if (!byId.ContainsKey(c.Id)) { byId[c.Id] = c; list.Add(c); }
                    continue;
                }
                Channel ch;
                if (!byId.TryGetValue((string)el.Attribute("channel") ?? "", out ch)) continue;
                var p = new Prog();
                p.Channel = ch;
                p.Start = ParseXmltvTime((string)el.Attribute("start"));
                p.Stop = ParseXmltvTime((string)el.Attribute("stop"));
                if (p.Start == DateTime.MinValue) continue;
                if (p.Stop == DateTime.MinValue) p.Stop = p.Start.AddMinutes(30);
                p.Title = (string)el.Element("title");
                p.Sub = (string)el.Element("sub-title");
                p.Desc = (string)el.Element("desc");
                XElement img = el.Element("icon");
                if (img != null) p.Image = (string)img.Attribute("src");
                XElement cat = el.Element("category");
                if (cat != null) p.Category = (string)cat;
                p.Premiere = el.Element("premiere") != null;
                p.Subtitles = el.Element("subtitles") != null;
                XElement rating = el.Element("rating");
                if (rating != null) p.Rating = (string)rating.Element("value");
                string onscreen = null, ns = null;
                foreach (XElement e in el.Elements("episode-num")) {
                    string sys = (string)e.Attribute("system");
                    if (sys == "onscreen") onscreen = (string)e; else if (sys == "xmltv_ns") ns = (string)e;
                }
                int season = 0, episode = 0;
                Match m = onscreen == null ? Match.Empty : Regex.Match(onscreen, @"S(\d+)\s*E(\d+)", RegexOptions.IgnoreCase);
                if (m.Success) { season = int.Parse(m.Groups[1].Value); episode = int.Parse(m.Groups[2].Value); }
                else if (ns != null) {
                    string[] parts = ns.Split('.');
                    int v;
                    if (parts.Length > 0 && int.TryParse(parts[0].Split('/')[0].Trim(), out v)) season = v + 1;
                    if (parts.Length > 1 && int.TryParse(parts[1].Split('/')[0].Trim(), out v)) episode = v + 1;
                }
                p.Episode = EpisodeText(season, episode);
                Clean(p);
                ch.Progs.Add(p);
            }
        }
        foreach (Channel c in list) c.Tidy();
        return list;
    }

    static string Str(Dictionary<string, object> d, string k) { object o; return d.TryGetValue(k, out o) && o != null ? Convert.ToString(o, CultureInfo.InvariantCulture) : null; }
    static long Num(Dictionary<string, object> d, string k) { object o; long v; return d.TryGetValue(k, out o) && o != null && long.TryParse(Convert.ToString(o, CultureInfo.InvariantCulture), out v) ? v : 0; }
    static bool Flag(Dictionary<string, object> d, string k) { object o; return d.TryGetValue(k, out o) && o is bool && (bool)o; }
    static JavaScriptSerializer Json() { var j = new JavaScriptSerializer(); j.MaxJsonLength = int.MaxValue; return j; }

    public static string SkyGroup(object sg) {
        if (sg == null) return "Documentaries and more";
        switch (Convert.ToInt32(sg)) {
            case 1: return "Shopping";
            case 2: return "Kids";
            case 3: return "Entertainment";
            case 4: return "Radio";
            case 5: return "News";
            case 6: return "Films";
            case 7: return "Sport";
            default: return "Documentaries and more";
        }
    }

    public static string TidySkyName(string n) {
        string s = (n ?? "").Trim();
        s = Regex.Replace(s, @"^SkySp\s*", "Sky Sports ");
        s = s.Replace("MainEv", "Main Event").Replace(" PL ", " Premier League ").Replace("F'ball", "Football")
             .Replace("ScFi/Hor", "Sci-Fi/Horror").Replace("Docmntrs", "Documentaries").Replace("Documntrs", "Documentaries")
             .Replace("ComedyCent", "Comedy Central").Replace("Crime+Inv", "Crime+Investigation").Replace("Animal Plnt", "Animal Planet")
             .Replace("Disc.", "Discovery ").Replace("NatGeo", "Nat Geo ");
        s = Regex.Replace(s, @"Discovery Sci(?!ence)", "Discovery Science");
        s = Regex.Replace(s, @"^Sky(?=[A-Z])", "Sky ");
        s = Regex.Replace(s, @"(?<=[A-Za-z0-9'\)\+])HD$", " HD");
        s = Regex.Replace(s, @"\s{2,}", " ").Trim();
        return s;
    }

    public static Dictionary<string, SkyService> ParseServices(string json) {
        var res = new Dictionary<string, SkyService>();
        var root = Json().DeserializeObject(json) as Dictionary<string, object>;
        object arr;
        if (root == null || !root.TryGetValue("services", out arr) || !(arr is object[])) throw new Exception("Sky's channel list has an unexpected layout.");
        foreach (object o in (object[])arr) {
            var d = o as Dictionary<string, object>;
            if (d == null) continue;
            var s = new SkyService();
            s.Sid = Str(d, "sid"); s.Name = Str(d, "t"); s.Number = (int)Num(d, "c");
            object sg; d.TryGetValue("sg", out sg);
            if (sg != null && Convert.ToInt32(sg) == 0) continue;   // Sky's own line-up channel
            s.Group = SkyGroup(sg);
            s.Adult = Flag(d, "adult") || (s.Number >= 900 && s.Number < 1000);
            if (!string.IsNullOrEmpty(s.Sid) && !res.ContainsKey(s.Sid)) res[s.Sid] = s;
        }
        return res;
    }

    static readonly Regex IrelandRx = new Regex(@"\bROI\b|RTÉ|^Virgin Media (One|Two|Three|Four)|^TG4", RegexOptions.IgnoreCase);
    static readonly Regex RadioRx = new Regex(@"\bRadio\b|\bFM\b|\bLW\b|^Capital|^Heart|^LBC|talkSPORT|^Smooth|Planet Rock|World Service|Asian Network|RNIB|Raidi|Lyric|BFBS", RegexOptions.IgnoreCase);
    static readonly Regex ShopRx = new Regex(@"QVC|Shop|TV Warehouse|Gemporia|\bTJC\b|Jewellery|Hobby Maker|Ideal World|High Street TV|Must Have|Best Direct", RegexOptions.IgnoreCase);
    static readonly Regex NewsRx = new Regex(@"News|^CNA$|Bloomberg|Euronews|France 24|NHK|TRT World|Arirang|Al Jazeera|Channels 24|CNBC|\bCNN\b|Parliament", RegexOptions.IgnoreCase);
    static readonly Regex FilmRx = new Regex(@"Film|Movies|Talking Pictures|Cinema", RegexOptions.IgnoreCase);
    static readonly Regex KidsRx = new Regex(@"CBBC|CBeebies|KIDS|Cartoon|Nick|Boomerang|Disney Jr|POP\b", RegexOptions.IgnoreCase);
    static readonly Regex RegionalRx = new Regex(@"^BBC One (?!London)|^BBC Two (NI|Wales)|^ITV1 (?!London)|^ITV\+1 (?!London)|^Channel 4 (?!London)|^Channel 4\+1 (?!London)|^STV|^UTV$|^BBC Scotland|^BBC ALBA|^S4C$", RegexOptions.IgnoreCase);

    /// <summary>Why the last ApplyChannelInfo couldn't read the channel list (null when it could), for the log.</summary>
    public static string ChannelInfoProblem;

    /// <summary>Groups, order, Sky service ids and which channels are shown to start with.</summary>
    public static void ApplyChannelInfo(List<Channel> fv, string channelsJson, Dictionary<string, SkyService> services) {
        var map = new Dictionary<string, Dictionary<string, object>>();
        ChannelInfoProblem = null;
        if (!string.IsNullOrEmpty(channelsJson)) {
            try {
                var root = Json().DeserializeObject(channelsJson) as Dictionary<string, object>;
                object arr;
                if (root != null && root.TryGetValue("channels", out arr) && arr is object[])
                    foreach (object o in (object[])arr) { var d = o as Dictionary<string, object>; string id = d == null ? null : Str(d, "xmltv_id"); if (id != null) map[id] = d; }
            } catch (Exception e) { ChannelInfoProblem = e.Message; }
        }
        foreach (Channel c in fv) {
            Dictionary<string, object> info;
            SkyService svc = null;
            if (map.TryGetValue(c.Id, out info) && Str(info, "src") == "sky") {
                string pid = Str(info, "provider_id");
                if (pid != null && services != null && services.TryGetValue(pid, out svc)) { c.SkySid = pid; c.Number = svc.Number; }
            }
            string n = c.Name;
            if (IrelandRx.IsMatch(n)) c.Group = "Ireland";
            else if (svc != null) c.Group = svc.Group;
            else if (RadioRx.IsMatch(n)) c.Group = "Radio";
            else if (ShopRx.IsMatch(n)) c.Group = "Shopping";
            else if (NewsRx.IsMatch(n)) c.Group = "News";
            else if (FilmRx.IsMatch(n)) c.Group = "Films";
            else if (KidsRx.IsMatch(n)) c.Group = "Kids";
            else c.Group = "Entertainment";
            if (c.Group != "Radio" && RadioRx.IsMatch(n) && !NewsRx.IsMatch(n)) c.Group = "Radio";
            c.DefaultShown = c.Group != "Radio" && c.Group != "Ireland" && c.Group != "Shopping" && !RegionalRx.IsMatch(n);
        }
    }

    static string NameKey(string n) { return Regex.Replace((n ?? "").ToLowerInvariant().Replace(" hd", ""), @"[^a-z0-9+]", ""); }

    /// <summary>Sky's channels that aren't already in the Freeview listings (no adult channels, one of HD/SD).</summary>
    public static List<Channel> SkyChannels(Dictionary<string, SkyService> services, List<Channel> fv) {
        var res = new List<Channel>();
        if (services == null) return res;
        var taken = new HashSet<string>(fv.Where(c => c.SkySid != null).Select(c => c.SkySid));
        var names = new HashSet<string>(fv.Select(c => NameKey(c.Name)));
        var seen = new HashSet<string>();
        foreach (SkyService s in services.Values.OrderBy(x => x.Number)) {
            if (s.Adult || taken.Contains(s.Sid)) continue;
            string name = TidySkyName(s.Name);
            string k = NameKey(name);
            if (names.Contains(k) || seen.Contains(k)) continue;   // the HD one comes first; skip its SD twin
            seen.Add(k);
            var c = new Channel();
            c.Key = "sky:" + s.Sid; c.Id = s.Sid; c.SkySid = s.Sid; c.Name = name; c.Source = "Sky";
            c.Number = s.Number; c.Group = s.Group; c.DefaultShown = false;
            res.Add(c);
        }
        return res;
    }

    public static int AddSkyEvents(string json, Channel c) {
        var root = Json().DeserializeObject(json) as Dictionary<string, object>;
        if (root == null) return 0;
        object evs;
        if (!root.TryGetValue("events", out evs) || !(evs is object[])) return 0;
        int n = 0;
        foreach (object o in (object[])evs) {
            var d = o as Dictionary<string, object>;
            if (d == null) continue;
            long st = Num(d, "st"), dur = Num(d, "d");
            if (st <= 0) continue;
            var p = new Prog();
            p.Channel = c;
            p.Start = DateTimeOffset.FromUnixTimeSeconds(st).LocalDateTime;
            p.Stop = p.Start.AddSeconds(dur > 0 ? dur : 1800);
            p.Title = Str(d, "t"); p.Desc = Str(d, "sy");
            p.Episode = EpisodeText((int)Num(d, "seasonnumber"), (int)Num(d, "episodenumber"));
            string uuid = Str(d, "programmeuuid");
            if (!string.IsNullOrEmpty(uuid)) p.Image = "https://images.metadata.sky.com/pd-image/" + uuid + "/cover";
            p.Rating = Str(d, "r");
            if (p.Rating == "--" || p.Rating == "") p.Rating = null;
            p.Subtitles = Flag(d, "s"); p.AudioDesc = Flag(d, "ad");
            bool isNew = Flag(d, "new");
            Clean(p);
            if (isNew) p.IsNew = true;
            c.Progs.Add(p);
            n++;
        }
        return n;
    }

    public static DateTime LastStop(IEnumerable<Channel> chans) {
        DateTime m = DateTime.Today.AddDays(1);
        foreach (Channel c in chans) if (c.Progs.Count > 0 && c.Progs[c.Progs.Count - 1].Stop > m) m = c.Progs[c.Progs.Count - 1].Stop;
        return m;
    }

    public static List<Prog> Search(IEnumerable<Channel> chans, string query, bool desc, int max) {
        var res = new List<Prog>();
        string[] words = (query ?? "").ToLowerInvariant().Split((char[])null, StringSplitOptions.RemoveEmptyEntries);
        if (words.Length == 0) return res;
        DateTime now = DateTime.Now;
        foreach (Channel c in chans) {
            for (int i = c.IndexAt(now); i < c.Progs.Count; i++) {
                Prog p = c.Progs[i];
                string hay = desc ? p.SearchAll : p.SearchText;
                bool all = true;
                foreach (string w in words) if (hay.IndexOf(w, StringComparison.Ordinal) < 0) { all = false; break; }
                if (all) res.Add(p);
            }
        }
        res.Sort((a, b) => { int x = a.Start.CompareTo(b.Start); return x != 0 ? x : a.Channel.Number.CompareTo(b.Channel.Number); });
        if (res.Count > max) res.RemoveRange(max, res.Count - max);
        return res;
    }

    public static List<Prog> Showings(IEnumerable<Channel> chans, string title) {
        var res = new List<Prog>();
        DateTime now = DateTime.Now;
        foreach (Channel c in chans)
            for (int i = c.IndexAt(now); i < c.Progs.Count; i++)
                if (string.Equals(c.Progs[i].Title, title, StringComparison.OrdinalIgnoreCase)) res.Add(c.Progs[i]);
        res.Sort((a, b) => a.Start.CompareTo(b.Start));
        return res;
    }

    // ---- Reminders: "once" keys are <channel key>|<start>, "every" keys are <channel key>|<title in lower case> ----
    public static void MarkReminders(IEnumerable<Channel> chans, ICollection<string> once, ICollection<string> every) {
        foreach (Channel c in chans)
            foreach (Prog p in c.Progs)
                p.Remind = once.Contains(p.Key) || every.Contains(c.Key + "|" + p.Title.ToLowerInvariant());
    }
    public static List<Prog> Due(IEnumerable<Channel> chans, int minutes, ICollection<string> fired) {
        var res = new List<Prog>();
        DateTime now = DateTime.Now, soon = now.AddMinutes(minutes), late = now.AddMinutes(-10);
        foreach (Channel c in chans)
            for (int i = c.IndexAt(now); i < c.Progs.Count; i++) {
                Prog p = c.Progs[i];
                if (p.Start > soon) break;
                if (p.Remind && p.Start >= late && !fired.Contains(p.Key)) res.Add(p);
            }
        return res;
    }
    public static Prog NextShowing(Channel c, string title) {
        if (c == null) return null;
        for (int i = c.IndexAt(DateTime.Now); i < c.Progs.Count; i++)
            if (string.Equals(c.Progs[i].Title, title, StringComparison.OrdinalIgnoreCase)) return c.Progs[i];
        return null;
    }
    public static int CountShowings(Channel c, string title) {
        int n = 0;
        if (c == null) return 0;
        for (int i = c.IndexAt(DateTime.Now); i < c.Progs.Count; i++)
            if (string.Equals(c.Progs[i].Title, title, StringComparison.OrdinalIgnoreCase)) n++;
        return n;
    }
}

/// <summary>Getting the listings, in the background. The screen checks Done now and then.</summary>
public class LoadJob {
    public volatile bool Done;
    public volatile string Status = "";
    public string Error;
    public string SkyProblem;
    public readonly List<string> Notes = new List<string>();
    public readonly List<string> LogOnly = new List<string>();   // written to the log only, never shown
    public List<Channel> Freeview;
    public List<Channel> SkyAll;
    public DateTime FreeviewTime;
    public int SkyFetched;
}

public class LogoJob { public int Loaded; public volatile bool Done; }

public class ImageJob { public string Url; public byte[] Bytes; public volatile bool Done; }

public static class Loader {
    public static string UserAgent = "TV-Channel-Guide/1.00";
    static Loader() { ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12; }

    public static LoadJob Start(string dataDir, string[] skySids, bool force) {
        var job = new LoadJob();
        Task.Factory.StartNew(() => Run(job, dataDir, skySids ?? new string[0], force), TaskCreationOptions.LongRunning);
        return job;
    }

    static bool Fresh(string path, double hours) {
        return File.Exists(path) && new FileInfo(path).Length > 0 && (DateTime.Now - File.GetLastWriteTime(path)).TotalHours < hours;
    }

    static HttpWebRequest Request(string url) {
        var req = (HttpWebRequest)WebRequest.Create(url);
        req.UserAgent = UserAgent;
        req.Timeout = 60000;
        req.ReadWriteTimeout = 120000;
        req.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;
        return req;
    }

    public static byte[] GetBytes(string url) {
        using (var resp = (HttpWebResponse)Request(url).GetResponse())
        using (var s = resp.GetResponseStream())
        using (var ms = new MemoryStream()) { s.CopyTo(ms); return ms.ToArray(); }
    }

    static string GetText(string url) { return Encoding.UTF8.GetString(GetBytes(url)); }

    /// <summary>Fetches a programme picture in the background; the screen shows it once Done.</summary>
    public static ImageJob GetImage(string url) {
        var job = new ImageJob();
        job.Url = url;
        Task.Factory.StartNew(() => {
            try { job.Bytes = GetBytes(url); } catch (Exception) { job.Bytes = null; }
            job.Done = true;
        });
        return job;
    }

    /// <summary>Downloads to a .part file first, so a failed download never spoils the copy already there.</summary>
    static void Download(string url, string path, Func<string, bool> looksRight) {
        string part = path + ".part";
        using (var resp = (HttpWebResponse)Request(url).GetResponse())
        using (var s = resp.GetResponseStream())
        using (var f = File.Create(part)) s.CopyTo(f);
        string head;
        using (var sr = new StreamReader(part, Encoding.UTF8)) { var buf = new char[400]; int n = sr.Read(buf, 0, buf.Length); head = new string(buf, 0, n); }
        if (looksRight != null && !looksRight(head)) { File.Delete(part); throw new Exception("the download wasn't a listings file"); }
        if (File.Exists(path)) File.Delete(path);
        File.Move(part, path);
    }

    static string When(DateTime t) { return Listings.DayName(t) + " " + t.ToString("HH:mm"); }

    static void Run(LoadJob job, string dataDir, string[] skySids, bool force) {
        try {
            string ldir = Path.Combine(dataDir, "Listings");
            string sdir = Path.Combine(ldir, "Sky");
            Directory.CreateDirectory(sdir);
            string fv = Path.Combine(ldir, "freeview.xml"), cj = Path.Combine(ldir, "freeview-channels.json"), sv = Path.Combine(ldir, "sky-channels.json");

            if (force || !Fresh(fv, 8)) {
                job.Status = "Downloading the Freeview and Freesat listings...";
                try { Download(Listings.FreeviewUrl, fv, h => h.Contains("<tv")); }
                catch (Exception e) {
                    if (File.Exists(fv)) job.Notes.Add("The Freeview listings couldn't be updated (" + e.Message + "), so the copy from " + When(File.GetLastWriteTime(fv)) + " is shown.");
                    else throw new Exception("The Freeview listings couldn't be downloaded: " + e.Message);
                }
            }
            if (force || !Fresh(cj, 24)) { try { Download(Listings.ChannelsUrl, cj, h => h.TrimStart().StartsWith("{")); } catch (Exception e) { job.LogOnly.Add("Couldn't update the Freeview channel list (the copy already there is used): " + e.Message); } }
            if (force || !Fresh(sv, 24)) {
                job.Status = "Getting Sky's channel list...";
                try { Download(Listings.SkyServicesUrl, sv, h => h.Contains("services")); }
                catch (Exception e) { job.SkyProblem = e.Message; }
            }

            job.Status = "Reading the listings...";
            List<Channel> list = Listings.ParseXmltv(fv);
            Dictionary<string, SkyService> services = null;
            if (File.Exists(sv)) {
                try { services = Listings.ParseServices(File.ReadAllText(sv, Encoding.UTF8)); }
                catch (Exception e) { job.SkyProblem = e.Message; }
            }
            Listings.ApplyChannelInfo(list, File.Exists(cj) ? File.ReadAllText(cj, Encoding.UTF8) : null, services);
            if (Listings.ChannelInfoProblem != null) job.LogOnly.Add("Couldn't read the Freeview channel list, so channels keep their plain order and groups: " + Listings.ChannelInfoProblem);
            List<Channel> sky = Listings.SkyChannels(services, list);

            var wanted = new HashSet<string>(skySids);
            List<Channel> pick = sky.Where(c => wanted.Contains(c.SkySid)).ToList();
            if (pick.Count > 0) FetchSky(job, sdir, pick, force);
            foreach (Channel c in pick) c.Tidy();

            job.Freeview = list;
            job.SkyAll = sky;
            job.FreeviewTime = File.GetLastWriteTime(fv);
        } catch (Exception e) {
            job.Error = e.Message;
        } finally {
            job.Done = true;
        }
    }

    static void FetchSky(LoadJob job, string sdir, List<Channel> pick, bool force) {
        DateTime today = DateTime.Today;
        // Tidy away old days.
        foreach (string f in Directory.GetFiles(sdir, "*.json")) {
            DateTime d;
            string name = Path.GetFileNameWithoutExtension(f);
            if (name.Length >= 8 && DateTime.TryParseExact(name.Substring(0, 8), "yyyyMMdd", CultureInfo.InvariantCulture, DateTimeStyles.None, out d) && d < today.AddDays(-2)) {
                try { File.Delete(f); } catch { }  // best effort: an old day's file is tried again next time
            }
        }
        bool failed = false;
        var json = new JavaScriptSerializer();
        json.MaxJsonLength = int.MaxValue;
        for (int day = -1; day <= 6; day++) {
            string ds = today.AddDays(day).ToString("yyyyMMdd", CultureInfo.InvariantCulture);
            var need = new List<string>();
            foreach (Channel c in pick) {
                string f = Path.Combine(sdir, ds + "_" + c.SkySid + ".json");
                bool have = File.Exists(f);
                if (!have || (day >= 0 && (force || !Fresh(f, 8)))) need.Add(c.SkySid);
            }
            for (int i = 0; i < need.Count && !failed; i += 10) {
                var batch = need.Skip(i).Take(10).ToList();
                job.Status = "Getting Sky's listings for " + Listings.DayName(today.AddDays(day)).ToLowerInvariant() + "...";
                try {
                    string text = GetText(string.Format(Listings.SkyScheduleUrl, ds, string.Join(",", batch)));
                    var root = json.DeserializeObject(text) as Dictionary<string, object>;
                    object sch;
                    if (root == null || !root.TryGetValue("schedule", out sch) || !(sch is object[])) throw new Exception("Sky's guide has an unexpected layout");
                    foreach (object o in (object[])sch) {
                        var d = o as Dictionary<string, object>;
                        object sid;
                        if (d == null || !d.TryGetValue("sid", out sid)) continue;
                        File.WriteAllText(Path.Combine(sdir, ds + "_" + Convert.ToString(sid, CultureInfo.InvariantCulture) + ".json"), json.Serialize(d), Encoding.UTF8);
                    }
                    job.SkyFetched += batch.Count;
                    Thread.Sleep(150);
                } catch (Exception e) {
                    failed = true;
                    job.SkyProblem = e.Message;
                }
            }
        }
        int unread = 0;
        string firstUnread = null;
        foreach (Channel c in pick) {
            for (int day = -1; day <= 6; day++) {
                string f = Path.Combine(sdir, today.AddDays(day).ToString("yyyyMMdd", CultureInfo.InvariantCulture) + "_" + c.SkySid + ".json");
                if (!File.Exists(f)) continue;
                try { Listings.AddSkyEvents(File.ReadAllText(f, Encoding.UTF8), c); }
                catch (Exception e) { if (++unread == 1) firstUnread = Path.GetFileName(f) + ": " + e.Message; }
            }
        }
        if (unread > 0) job.LogOnly.Add("Couldn't read " + unread + " saved Sky listings file(s), so those days may be missing; first: " + firstUnread);
    }

    public static LogoJob StartLogos(string dir, List<Channel> chans) {
        var job = new LogoJob();
        var list = chans.Where(c => c.Logo == null && !string.IsNullOrEmpty(c.LogoUrl)).ToList();
        Task.Factory.StartNew(() => {
            try {
                Directory.CreateDirectory(dir);
                var opts = new ParallelOptions();
                opts.MaxDegreeOfParallelism = 6;
                Parallel.ForEach(list, opts, c => {
                    try {
                        string name = Regex.Replace(Path.GetFileName(new Uri(c.LogoUrl).AbsolutePath), @"[^A-Za-z0-9._+-]", "_");
                        if (name.Length == 0) return;
                        string f = Path.Combine(dir, name);
                        if (!File.Exists(f) || new FileInfo(f).Length == 0) File.WriteAllBytes(f, GetBytes(c.LogoUrl));
                        ImageSource img = LoadImage(f, 48);
                        if (img != null) { c.Logo = img; Interlocked.Increment(ref job.Loaded); }
                    } catch { }  // best effort: a logo that can't be fetched is left out and tried again next time
                });
            } finally { job.Done = true; }
        }, TaskCreationOptions.LongRunning);
        return job;
    }

    public static ImageSource LoadImage(string path, int height) {
        try {
            var b = new BitmapImage();
            b.BeginInit();
            b.CacheOption = BitmapCacheOption.OnLoad;
            b.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            b.DecodePixelHeight = height;
            b.StreamSource = new MemoryStream(File.ReadAllBytes(path));
            b.EndInit();
            b.Freeze();
            return b;
        } catch { return null; }
    }
}

public class ProgEventArgs : EventArgs {
    public Prog Prog { get; private set; }
    public Channel Channel { get; private set; }
    public ProgEventArgs(Prog p, Channel c) { Prog = p; Channel = c; }
}

/// <summary>The channel and time grid. Drawn by hand (only the part on screen), so a week of
/// a few hundred channels scrolls smoothly.</summary>
public class GuideView : FrameworkElement {
    public List<Channel> Rows = new List<Channel>();
    public DateTime Origin = DateTime.Today;
    public DateTime End = DateTime.Today.AddDays(1);
    public double Px = 5, RowH = 58, NameW = 230, HeadH = 34;
    public Prog Selected;
    public Brush PageB, CardB, LineB, InkB, SoftB, AccentB, HoverB, SelectB, NowB, BandB, BadB, WarnB, GoldB, LogoB;
    public event EventHandler ViewChanged;
    public event EventHandler<ProgEventArgs> ProgClicked;
    public event EventHandler<ProgEventArgs> StarClicked;
    double h, v;
    readonly Typeface ui, uiBold, icons;
    Point down; bool pressed, dragging; double downH, downV;
    Prog hoverProg; Channel hoverChan;

    public GuideView() {
        Focusable = true;
        FocusVisualStyle = null;
        ClipToBounds = true;
        var ff = new FontFamily("Segoe UI");
        ui = new Typeface(ff, FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
        uiBold = new Typeface(ff, FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
        icons = new Typeface(new FontFamily("Segoe MDL2 Assets"), FontStyles.Normal, FontWeights.Normal, FontStretches.Normal);
        ToolTipService.SetInitialShowDelay(this, 600);
        ToolTipService.SetShowDuration(this, 20000);
    }

    public double ExtentW { get { return Math.Max(0, (End - Origin).TotalMinutes * Px); } }
    public double ExtentH { get { return Rows.Count * RowH; } }
    public double ViewW { get { return Math.Max(0, ActualWidth - NameW); } }
    public double ViewH { get { return Math.Max(0, ActualHeight - HeadH); } }
    public double HOffset {
        get { return h; }
        set { double n = Math.Max(0, Math.Min(value, Math.Max(0, ExtentW - ViewW))); if (n != h) { h = n; Changed(); } }
    }
    public double VOffset {
        get { return v; }
        set { double n = Math.Max(0, Math.Min(value, Math.Max(0, ExtentH - ViewH))); if (n != v) { v = n; Changed(); } }
    }
    public DateTime LeftTime { get { return Origin.AddMinutes(h / Px); } }

    void Changed() { InvalidateVisual(); EventHandler e = ViewChanged; if (e != null) e(this, EventArgs.Empty); }
    public void Refresh() { h = Math.Max(0, Math.Min(h, Math.Max(0, ExtentW - ViewW))); v = Math.Max(0, Math.Min(v, Math.Max(0, ExtentH - ViewH))); Changed(); }
    public void ShowTime(DateTime t) { HOffset = (t - Origin).TotalMinutes * Px; }
    public void SetZoom(double px) { DateTime lt = LeftTime; Px = px; h = 0; HOffset = (lt - Origin).TotalMinutes * Px; Changed(); }
    public void Reveal(Prog p) {
        if (p == null) return;
        int r = Rows.IndexOf(p.Channel);
        if (r >= 0) {
            double top = r * RowH;
            if (top < v) VOffset = top; else if (top + RowH > v + ViewH) VOffset = top + RowH - ViewH;
        }
        double x1 = (p.Start - Origin).TotalMinutes * Px;
        if (x1 < h || x1 > h + ViewW - 80) HOffset = x1 - 30 * Px;
        InvalidateVisual();
    }

    protected override void OnRenderSizeChanged(SizeChangedInfo info) { base.OnRenderSizeChanged(info); Refresh(); }

    FormattedText Text(string s, Typeface tf, double size, Brush b, double maxW) {
        var ft = new FormattedText(s ?? "", CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, tf, size, b, VisualTreeHelper.GetDpi(this).PixelsPerDip);
        if (maxW > 0) { ft.MaxTextWidth = Math.Max(1, maxW); ft.MaxLineCount = 1; ft.Trimming = TextTrimming.CharacterEllipsis; }
        return ft;
    }

    protected override void OnRender(DrawingContext dc) {
        double W = ActualWidth, H = ActualHeight;
        if (W <= 0 || H <= 0 || CardB == null) return;
        DateTime now = DateTime.Now;
        DateTime t0 = Origin.AddMinutes(h / Px), t1 = Origin.AddMinutes((h + ViewW) / Px);
        int r0 = Math.Max(0, (int)Math.Floor(v / RowH)), r1 = Math.Min(Rows.Count - 1, (int)Math.Floor((v + ViewH) / RowH));
        var line = new Pen(LineB, 1);
        var selPen = new Pen(AccentB, 2);
        dc.DrawRectangle(PageB, null, new Rect(0, 0, W, H));

        // Programmes
        dc.PushClip(new RectangleGeometry(new Rect(NameW, HeadH, ViewW, ViewH)));
        for (DateTime m = t0.Date.AddDays(1); m <= t1; m = m.AddDays(1)) {
            double mx = NameW + (m - Origin).TotalMinutes * Px - h;
            dc.DrawRectangle(AccentB, null, new Rect(mx - 1, HeadH, 2, H - HeadH));
        }
        for (int r = r0; r <= r1; r++) {
            Channel c = Rows[r];
            double y = HeadH + r * RowH - v;
            dc.DrawLine(line, new Point(NameW, y + RowH - 0.5), new Point(W, y + RowH - 0.5));
            if (c.Progs.Count == 0) {
                string why = c.Source == "Sky" ? "No listings: Sky's guide couldn't be reached. Refresh tries again." : "No listings for this channel.";
                dc.DrawText(Text(why, ui, 12.5, SoftB, ViewW - 20), new Point(NameW + 12, y + RowH / 2 - 9));
                continue;
            }
            for (int i = c.IndexAt(t0); i < c.Progs.Count; i++) {
                Prog p = c.Progs[i];
                if (p.Start >= t1) break;
                double x1 = NameW + (p.Start - Origin).TotalMinutes * Px - h, x2 = NameW + (p.Stop - Origin).TotalMinutes * Px - h;
                var rect = new Rect(x1 + 1.5, y + 3, Math.Max(1, x2 - x1 - 3), RowH - 6);
                bool on = p.Start <= now && now < p.Stop, past = p.Stop <= now, sel = p == Selected, hov = p == hoverProg;
                Brush fill = sel ? SelectB : hov ? HoverB : on ? NowB : past ? BandB : CardB;
                dc.DrawRoundedRectangle(fill, sel ? selPen : null, rect, 5, 5);
                if (on && rect.Width > 10) {
                    double frac = (now - p.Start).TotalMinutes / Math.Max(1, (p.Stop - p.Start).TotalMinutes);
                    dc.DrawRoundedRectangle(AccentB, null, new Rect(rect.X + 5, rect.Bottom - 6, Math.Max(2, (rect.Width - 10) * frac), 3), 1.5, 1.5);
                }
                double tx = Math.Max(x1, NameW) + 10, room = x2 - tx - 8;
                if (p.Remind) room -= 20;
                if (room > 14) {
                    dc.DrawText(Text(p.Title, uiBold, 13.5, past ? SoftB : InkB, room), new Point(tx, y + 9));
                    string second = p.TimeText + (string.IsNullOrEmpty(p.Sub) ? "" : "   " + p.Sub);
                    dc.DrawText(Text(second, ui, 12, SoftB, room), new Point(tx, y + 30));
                }
                if (p.Remind && x2 - 24 > NameW) dc.DrawText(Text("", icons, 13, WarnB, 0), new Point(x2 - 24, y + 10));
            }
        }
        dc.Pop();

        // The red "now" line
        double nx = NameW + (now - Origin).TotalMinutes * Px - h;
        bool showNow = nx >= NameW && nx <= W;
        if (showNow) dc.DrawRectangle(BadB, null, new Rect(nx - 1, HeadH, 2, H - HeadH));

        // Time header
        dc.DrawRectangle(CardB, null, new Rect(NameW, 0, Math.Max(0, W - NameW), HeadH));
        dc.PushClip(new RectangleGeometry(new Rect(NameW, 0, ViewW, HeadH)));
        DateTime tick = new DateTime(t0.Year, t0.Month, t0.Day, t0.Hour, t0.Minute >= 30 ? 30 : 0, 0);
        for (; tick <= t1; tick = tick.AddMinutes(30)) {
            double x = NameW + (tick - Origin).TotalMinutes * Px - h;
            bool midnight = tick.TimeOfDay == TimeSpan.Zero, hour = tick.Minute == 0;
            dc.DrawRectangle(midnight ? AccentB : LineB, null, new Rect(x - 0.5, midnight ? 4 : HeadH - 9, midnight ? 2 : 1, midnight ? HeadH - 4 : 9));
            string label = midnight ? Listings.DayName(tick) : tick.ToString("HH:mm");
            dc.DrawText(Text(label, hour ? uiBold : ui, 12.5, midnight ? AccentB : hour ? InkB : SoftB, 0), new Point(x + 6, 8));
        }
        if (showNow) {
            var g = new StreamGeometry();
            using (StreamGeometryContext sg = g.Open()) {
                sg.BeginFigure(new Point(nx - 6, HeadH - 8), true, true);
                sg.LineTo(new Point(nx + 6, HeadH - 8), true, false);
                sg.LineTo(new Point(nx, HeadH), true, false);
            }
            g.Freeze();
            dc.DrawGeometry(BadB, null, g);
        }
        dc.Pop();
        dc.DrawLine(line, new Point(0, HeadH - 0.5), new Point(W, HeadH - 0.5));

        // Channel column
        dc.DrawRectangle(CardB, null, new Rect(0, HeadH, NameW, Math.Max(0, H - HeadH)));
        dc.PushClip(new RectangleGeometry(new Rect(0, HeadH, NameW, ViewH)));
        for (int r = r0; r <= r1; r++) {
            Channel c = Rows[r];
            double y = HeadH + r * RowH - v;
            if (c == hoverChan) dc.DrawRectangle(HoverB, null, new Rect(0, y, NameW, RowH));
            dc.DrawLine(line, new Point(0, y + RowH - 0.5), new Point(NameW, y + RowH - 0.5));
            var box = new Rect(10, y + 9, 62, RowH - 18);
            dc.DrawRoundedRectangle(LogoB, null, box, 5, 5);
            if (c.Logo != null && c.Logo.Width > 0 && c.Logo.Height > 0) {
                double s = Math.Min((box.Width - 8) / c.Logo.Width, (box.Height - 6) / c.Logo.Height);
                double iw = c.Logo.Width * s, ih = c.Logo.Height * s;
                dc.DrawImage(c.Logo, new Rect(box.X + (box.Width - iw) / 2, box.Y + (box.Height - ih) / 2, iw, ih));
            } else {
                string tag = c.Number < 10000 ? c.Number.ToString() : "TV";
                var ft = Text(tag, uiBold, 12, Brushes.DimGray, 0);
                dc.DrawText(ft, new Point(box.X + (box.Width - ft.Width) / 2, box.Y + (box.Height - ft.Height) / 2));
            }
            double room = NameW - 84 - 34;
            dc.DrawText(Text(c.Name, uiBold, 13.5, InkB, room), new Point(84, y + 10));
            dc.DrawText(Text((c.Number < 10000 ? c.Number + "  ·  " : "") + c.Group, ui, 11.5, SoftB, room), new Point(84, y + 31));
            if (c.Favourite || c == hoverChan)
                dc.DrawText(Text(c.Favourite ? "" : "", icons, 15, c.Favourite ? GoldB : SoftB, 0), new Point(NameW - 30, y + RowH / 2 - 9));
        }
        dc.Pop();
        dc.DrawLine(line, new Point(NameW - 0.5, 0), new Point(NameW - 0.5, H));

        // Corner: the day at the left edge
        dc.DrawRectangle(CardB, null, new Rect(0, 0, NameW - 0.5, HeadH - 0.5));
        DateTime leftDay = t0.AddMinutes(20);
        string corner = Listings.DayName(leftDay) == leftDay.ToString("ddd d MMM", Listings.UK) ? Listings.DayName(leftDay) : Listings.DayName(leftDay) + "  ·  " + leftDay.ToString("ddd d MMM", Listings.UK);
        dc.DrawText(Text(corner, uiBold, 13.5, InkB, NameW - 20), new Point(12, 8));
    }

    Prog ProgAt(Point pt, out Channel chan) {
        chan = null;
        if (pt.Y < HeadH) return null;
        int r = (int)Math.Floor((pt.Y - HeadH + v) / RowH);
        if (r < 0 || r >= Rows.Count) return null;
        chan = Rows[r];
        if (pt.X < NameW) return null;
        return chan.At(Origin.AddMinutes((pt.X - NameW + h) / Px));
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e) {
        Focus();
        down = e.GetPosition(this); downH = h; downV = v;
        pressed = true; dragging = false;
        CaptureMouse();
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e) {
        Point pt = e.GetPosition(this);
        if (pressed && IsMouseCaptured) {
            Vector d = pt - down;
            if (!dragging && (Math.Abs(d.X) > 4 || Math.Abs(d.Y) > 4)) { dragging = true; Cursor = Cursors.SizeAll; ToolTip = null; }
            if (dragging) { HOffset = downH - d.X; VOffset = downV - d.Y; }
            return;
        }
        Channel c;
        Prog p = ProgAt(pt, out c);
        Channel hc = (c != null && pt.X < NameW) ? c : null;
        if (p != hoverProg || hc != hoverChan) {
            hoverProg = p; hoverChan = hc;
            InvalidateVisual();
            if (p != null) ToolTip = p.FullTitle + "\n" + p.ChannelName + "  ·  " + p.DayText + "  " + p.TimeText + (string.IsNullOrEmpty(p.Desc) ? "" : "\n\n" + Listings.Cut(p.Desc, 240));
            else if (hc != null) ToolTip = hc.Name + "\n" + hc.Info + "\n\n" + (hc.Favourite ? "The star takes it out of your favourites." : "The star makes it a favourite.");
            else ToolTip = null;
        }
        Cursor = (p != null || (hc != null && pt.X > NameW - 38)) ? Cursors.Hand : null;
    }

    protected override void OnMouseLeave(MouseEventArgs e) {
        if (hoverProg != null || hoverChan != null) { hoverProg = null; hoverChan = null; InvalidateVisual(); }
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) {
        if (!pressed) return;
        pressed = false;
        ReleaseMouseCapture();
        Cursor = null;
        if (dragging) { dragging = false; return; }
        Point pt = e.GetPosition(this);
        Channel c;
        Prog p = ProgAt(pt, out c);
        if (c != null && pt.X < NameW) {
            if (pt.X > NameW - 38) { EventHandler<ProgEventArgs> s = StarClicked; if (s != null) s(this, new ProgEventArgs(null, c)); }
            return;
        }
        if (p != null) {
            Selected = p;
            InvalidateVisual();
            EventHandler<ProgEventArgs> pc = ProgClicked;
            if (pc != null) pc(this, new ProgEventArgs(p, c));
        }
    }

    protected override void OnMouseWheel(MouseWheelEventArgs e) {
        if ((Keyboard.Modifiers & ModifierKeys.Shift) != 0) HOffset -= e.Delta * 1.5; else VOffset -= e.Delta * 0.9;
        e.Handled = true;
    }

    protected override void OnKeyDown(KeyEventArgs e) {
        switch (e.Key) {
            case Key.Left: HOffset -= 30 * Px; break;
            case Key.Right: HOffset += 30 * Px; break;
            case Key.Up: VOffset -= RowH; break;
            case Key.Down: VOffset += RowH; break;
            case Key.PageUp: VOffset -= ViewH; break;
            case Key.PageDown: VOffset += ViewH; break;
            default: return;
        }
        e.Handled = true;
    }
}
}

'@
}
[Tvg.Loader]::UserAgent = "TV-Channel-Guide/$script:AppVersion"
#endregion CORE

#region CHANNELS
# ---------------------------------------------------------------------------
#  Channels, reminders and loading
# ---------------------------------------------------------------------------
$script:Freeview = New-Object 'System.Collections.Generic.List[Tvg.Channel]'
$script:SkyAll   = New-Object 'System.Collections.Generic.List[Tvg.Channel]'
$script:Channels = New-Object 'System.Collections.Generic.List[Tvg.Channel]'
$script:ShownList = New-Object 'System.Collections.Generic.List[Tvg.Channel]'
$script:ByKey = @{}
$script:Reminders = New-Object 'System.Collections.Generic.List[object]'
$script:Fired = New-KeySet @()
$script:Tab = 'Guide'
$script:ZoomLevels = @(3, 4, 5, 6.5, 8)

function Test-ChannelShown([Tvg.Channel]$C) {
    if ($C.DefaultShown) { return -not $script:Hidden.Contains($C.Key) }
    return $script:Added.Contains($C.Key)
}

function Update-ChannelState {
    <# Shown and favourite flags from the settings, the channels in use and the reminder bells. #>
    # Your region's BBC One, ITV1, Channel 4 (and +1s) take the usual 101-104 places, as on a TV;
    # Sky's own list only numbers London's that way.
    if (-not $script:OrigNumber) { $script:OrigNumber = @{}; foreach ($c in $script:Freeview) { $script:OrigNumber[$c.Key] = $c.Number } }
    $mine = if ($script:Settings.Region) { Get-RegionKey $script:Settings.Region } else { Get-RegionKey 'London' }
    $onSky = $script:Settings.Watch -eq 'Sky'
    $script:PlainNames = New-KeySet @($script:Freeview | Where-Object { $_.Name -notmatch '\sHD$' } | ForEach-Object { ConvertTo-ChannelMatch $_.Name })
    foreach ($c in $script:Freeview) {
        $n = $script:OrigNumber[$c.Key]
        if ($null -eq $n) { $n = 10000 }
        if ($onSky) {
            if ($mine.Contains($c.Key)) {
                $k = $c.Key
                if ($k -match '^fv:BBCOne') { $n = 101 }
                elseif ($k -match '^fv:BBCTwo') { $n = 102 }
                elseif ($k -match '^fv:(ITV1Plus1|STV\w*Plus1)') { $n = 203 }
                elseif ($k -match '^fv:(ITV1|STV|UTV)') { $n = 103 }
                elseif ($k -match '^fv:Channel4Plus1') { $n = 204 }
                elseif ($k -match '^fv:Channel4') { $n = 104 }
            }
        } else {
            $n = Get-FreeviewNumber $c $mine.Contains($c.Key)
        }
        $c.Number = $n
        $c.NumText = if ($n -lt 10000) { "$(if ($onSky) { 'Sky' } else { 'Freeview' }) $n" } else { $null }
    }
    foreach ($c in $script:SkyAll) { $c.NumText = if ($c.Number -lt 10000) { "Sky $($c.Number)" } else { $null } }
    $all = New-Object 'System.Collections.Generic.List[Tvg.Channel]'
    foreach ($c in $script:Freeview) { $all.Add($c) }
    # Sky's own channels only with a Sky box
    if ($onSky) { foreach ($c in $script:SkyAll) { if ($script:Added.Contains($c.Key)) { $all.Add($c) } } }
    $shown = New-Object 'System.Collections.Generic.List[Tvg.Channel]'
    $script:ByKey = @{}
    foreach ($c in $all) {
        $c.Shown = Test-ChannelShown $c
        $c.Favourite = $script:Favs.Contains($c.Key)
        $script:ByKey[$c.Key] = $c
        if ($c.Shown) { $shown.Add($c) }
    }
    $script:Channels = $all
    $script:ShownList = $shown
    Update-ReminderMark
}

function Get-SkySid {
    if ($script:Settings.Watch -ne 'Sky') { return [string[]]@() }
    return [string[]]@($script:Added | Where-Object { $_ -like 'sky:*' } | ForEach-Object { $_.Substring(4) })
}

function Get-GuideRow {
    <# The channels for the guide and Now and next, in order: favourites first in My channels. #>
    $show = $script:Settings.Show
    $rows = @($script:ShownList | Where-Object { $show -eq 'Mine' -or ($show -eq 'Fav' -and $_.Favourite) -or $_.Group -eq $show })
    if ($show -eq 'Mine') { $rows = @($rows | Sort-Object @{ Expression = { -not $_.Favourite } }, Number, Name) }
    else { $rows = @($rows | Sort-Object Number, Name) }
    $list = New-Object 'System.Collections.Generic.List[Tvg.Channel]'
    foreach ($r in $rows) { $list.Add($r) }
    return , $list
}

# ---- Reminders ----
function Read-Reminder {
    $script:Reminders.Clear()
    if (-not (Test-Path -LiteralPath $script:RemindPath)) { return }
    try {
        $j = Get-Content -LiteralPath $script:RemindPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($r in @($j.Reminders)) {
            if (-not $r -or -not $r.Channel -or -not $r.Title) { continue }
            $script:Reminders.Add([pscustomobject]@{ Kind = [string]$r.Kind; Channel = [string]$r.Channel; ChannelName = [string]$r.ChannelName; Title = [string]$r.Title; Start = [string]$r.Start })
        }
        foreach ($f in @($j.Fired)) { if ($f) { [void]$script:Fired.Add([string]$f) } }
    } catch { Write-AppLog "reminders.json couldn't be read: $($_.Exception.Message)" }
}

function Save-Reminder {
    try {
        $o = [pscustomobject]@{ Reminders = $script:Reminders.ToArray(); Fired = @($script:Fired | Sort-Object) }
        ConvertTo-Json -InputObject $o -Depth 4 | Set-Content -LiteralPath $script:RemindPath -Encoding UTF8
    } catch { Write-AppLog "reminders.json couldn't be saved: $($_.Exception.Message)" }
}

function Update-ReminderMark {
    $once = New-KeySet @(); $every = New-KeySet @()
    foreach ($r in $script:Reminders) {
        if ($r.Kind -eq 'Every') { [void]$every.Add("$($r.Channel)|$($r.Title.ToLowerInvariant())") }
        else { [void]$once.Add("$($r.Channel)|$($r.Start)") }
    }
    [Tvg.Listings]::MarkReminders($script:Channels, $once, $every)
}

function Update-AfterReminder([string]$Message) {
    Save-Reminder
    Update-ReminderMark
    if ($script:View) { $script:View.InvalidateVisual() }
    Update-DetailButton
    Show-Reminders
    if ($Message) { Set-Status $Message 'Good' }
}

function Add-Reminder([Tvg.Prog]$P, [string]$Kind) {
    if (-not $P) { return }
    $r = [pscustomobject]@{ Kind = $Kind; Channel = $P.Channel.Key; ChannelName = $P.Channel.Name; Title = $P.Title; Start = $P.StartKey }
    if ($Kind -eq 'Every') { $r.Start = '' }
    $script:Reminders.Add($r)
    $what = if ($Kind -eq 'Every') { "every showing of $($P.Title) on $($P.Channel.Name)" } else { "$($P.Title) ($(Format-Day $P.Start) at $($P.Start.ToString('HH:mm')))" }
    Update-AfterReminder "Reminder set for $what. It pops up $($script:Settings.RemindMinutes) minutes before, while $script:AppName is open."
}

function Remove-ReminderFor([Tvg.Prog]$P) {
    $once = @($script:Reminders | Where-Object { $_.Kind -ne 'Every' -and $_.Channel -eq $P.Channel.Key -and $_.Start -eq $P.StartKey })
    if ($once.Count) {
        foreach ($r in $once) { [void]$script:Reminders.Remove($r) }
        Update-AfterReminder "Reminder taken off $($P.Title)."
        return
    }
    $every = @($script:Reminders | Where-Object { $_.Kind -eq 'Every' -and $_.Channel -eq $P.Channel.Key -and $_.Title -eq $P.Title })
    if ($every.Count) {
        if (-not (Show-AppMessage "This is one of the reminders for every showing of $($P.Title) on $($P.Channel.Name). Stop reminding you about all of them?" 'Reminders' 'Stop all of them' 'Keep them')) { return }
        foreach ($r in $every) { [void]$script:Reminders.Remove($r) }
        Update-AfterReminder "No more reminders for $($P.Title) on $($P.Channel.Name)."
    }
}

function Test-Reminder {
    <# Every 20 seconds: pop up any reminder that's due, and tidy away old ones. #>
    if (-not $script:Channels.Count) { return }
    $min = 5; [void][int]::TryParse($script:Settings.RemindMinutes, [ref]$min)
    $due = [Tvg.Listings]::Due($script:Channels, $min, $script:Fired)
    foreach ($p in $due) {
        [void]$script:Fired.Add($p.Key)
        Write-AppLog "Reminder: $($p.Title) on $($p.Channel.Name) at $($p.StartKey)"
        Show-ReminderPopup $p
    }
    $changed = $due.Count -gt 0
    $cutoff = (Get-Date).AddHours(-1).ToString('yyyy-MM-ddTHH:mm')
    foreach ($r in @($script:Reminders | Where-Object { $_.Kind -ne 'Every' -and $_.Start -and $_.Start -lt $cutoff })) { [void]$script:Reminders.Remove($r); $changed = $true }
    $old = (Get-Date).AddDays(-2).ToString('yyyy-MM-ddTHH:mm')
    foreach ($f in @($script:Fired | Where-Object { $_.Substring($_.LastIndexOf('|') + 1) -lt $old })) { [void]$script:Fired.Remove($f); $changed = $true }
    if ($changed) { Save-Reminder; Show-Reminders }
}

$script:PopupXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="440" ResizeMode="NoResize" Topmost="True" ShowActivated="True" WindowStartupLocation="Manual"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="20,16,20,16">
    <StackPanel Orientation="Horizontal">
      <TextBlock Text="&#xE7ED;" FontFamily="Segoe MDL2 Assets" FontSize="16" Foreground="{Warn}" VerticalAlignment="Center" Margin="0,0,10,0"/>
      <TextBlock x:Name="PopWhen" FontWeight="SemiBold" Foreground="{Warn}" VerticalAlignment="Center"/>
    </StackPanel>
    <TextBlock x:Name="PopTitle" FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,8,0,0"/>
    <TextBlock x:Name="PopInfo" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,4,0,0"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
      <Button x:Name="PopShow" Content="Show in the guide"/>
      <Button x:Name="PopOk" Content="OK" Style="{StaticResource Accent}" MinWidth="80" Margin="0" IsDefault="True" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-ReminderPopup([Tvg.Prog]$P) {
    $w = New-XamlWindow $script:PopupXaml
    $w.Title = "$script:AppName reminder"
    $w.Icon = $script:Window.Icon
    $mins = [Math]::Round(($P.Start - (Get-Date)).TotalMinutes)
    $w.FindName('PopWhen').Text = if ($mins -le 0) { 'On now' } elseif ($mins -eq 1) { 'Starting in 1 minute' } else { "Starting in $mins minutes" }
    $w.FindName('PopTitle').Text = $P.FullTitle
    $w.FindName('PopInfo').Text = "$($P.Start.ToString('HH:mm')) to $($P.Stop.ToString('HH:mm')) on $($P.Channel.Name)"
    $w.Tag = $P
    $w.FindName('PopOk').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    $w.FindName('PopShow').Add_Click({
            $pw = [Windows.Window]::GetWindow($this); $prog = $pw.Tag; $pw.Close()
            Invoke-Safely { Show-InGuide $prog -Bring }
        })
    $area = [Windows.SystemParameters]::WorkArea
    $w.Add_Loaded({ $wa = [Windows.SystemParameters]::WorkArea; $this.Left = $wa.Right - $this.ActualWidth - 16; $this.Top = $wa.Bottom - $this.ActualHeight - 16 })
    $w.Left = $area.Right - 456; $w.Top = $area.Bottom - 240
    try { [System.Media.SystemSounds]::Asterisk.Play() } catch { Write-Verbose 'no sound' }
    $w.Show()
}

# ---- Loading ----
function Start-Load([bool]$Force) {
    if ($script:Job) { return }
    $script:Job = [Tvg.Loader]::Start($script:DataDir, (Get-SkySid), $Force)
    $script:UI.BtnRefresh.IsEnabled = $false
    Set-Status 'Getting the listings...'
    $script:JobTimer.Start()
}

function Update-Job {
    <# Ticks while listings or logos are being fetched. #>
    $ui = $script:UI
    $job = $script:Job
    if ($job) {
        if (-not $job.Done) {
            Set-Status $job.Status
            if ($ui.LoadPanel.Visibility -eq 'Visible') { $ui.LoadText.Text = $job.Status }
            return
        }
        $script:Job = $null
        $ui.BtnRefresh.IsEnabled = $true
        Complete-Load $job
    }
    $lj = $script:LogoJob
    if ($lj) {
        if ($lj.Loaded -ne $script:LogosSeen) {
            $script:LogosSeen = $lj.Loaded
            $script:View.InvalidateVisual()
        }
        if ($lj.Done) {
            $script:LogoJob = $null
            if ($script:Tab -eq 'Now') { Show-NowNext }
        }
    }
    if (-not $script:Job -and -not $script:LogoJob) { $script:JobTimer.Stop() }
}

function Complete-Load($Job) {
    foreach ($l in @($Job.LogOnly)) { Write-AppLog $l }
    $ui = $script:UI
    if ($Job.Error) {
        Write-AppLog "Load failed: $($Job.Error)"
        if (-not $script:Freeview.Count) {
            $ui.LoadPanel.Visibility = 'Visible'
            $ui.LoadText.Text = "$($Job.Error)`n`nCheck the internet connection, then press Try again."
            $ui.BtnRetry.Visibility = 'Visible'
        }
        Set-Status $Job.Error 'Bad'
        return
    }
    $keepLeft = if ($script:Freeview.Count) { $script:View.LeftTime } else { $null }
    $keepTop = $script:View.VOffset
    $keepKey = if ($script:Current) { $script:Current.Key } else { $null }
    $script:Freeview = $Job.Freeview
    $script:OrigNumber = $null
    $script:SkyAll = $Job.SkyAll
    $script:SkyProblem = $Job.SkyProblem
    $script:ListingsTime = $Job.FreeviewTime
    $script:LastLoad = Get-Date
    Update-ChannelState
    $ui.LoadPanel.Visibility = 'Collapsed'

    Update-ShowList
    Show-Guide
    if ($keepLeft) { $script:View.ShowTime($keepLeft); $script:View.VOffset = $keepTop }
    else { Show-Now }
    if ($keepKey) {
        $parts = $keepKey -split '\|'
        $c = $script:ByKey[$parts[0]]
        $p = if ($c) { @($c.Progs | Where-Object { $_.StartKey -eq $parts[1] })[0] } else { $null }
        Show-Programme $p
    }
    if ($script:Tab -eq 'Now') { Show-NowNext }
    if ($script:Tab -eq 'Search') { Show-Search }
    Show-Reminders
    Update-Summary

    $notes = @($Job.Notes)
    $skyWanted = @(Get-SkySid).Count
    if ($script:SkyProblem -and ($skyWanted -or -not $script:SkyAll.Count)) {
        $notes += "Sky's guide couldn't be reached ($($script:SkyProblem)), so Sky channels may be missing listings. The Freeview and Freesat listings are fine; Refresh tries Sky again."
    }
    if ($notes.Count) { Set-Status ($notes -join ' ') 'Warn'; foreach ($n in $notes) { Write-AppLog $n } }
    elseif (-not $script:Settings.Region) { Set-Status "Listings up to date. This shows London's BBC One, ITV1 and Channel 4: press the Your TV button at the top to choose your region and Freeview or Sky." 'Good' }
    else { Set-Status "Listings up to date: $($script:Channels.Count) channels with programmes until $(Format-Day $script:View.End)." 'Good' }

    $script:LogoJob = [Tvg.Loader]::StartLogos($script:LogosDir, $script:Channels)
    $script:LogosSeen = 0
    $script:JobTimer.Start()

    # First start: ask for the TV region once the guide is on screen (the Your TV button at the top changes it later)
    if (-not $script:Settings.Region -and $script:Settings.RegionAsked -ne 'True') {
        $script:Settings.RegionAsked = 'True'
        Save-AppSetting
        [void]$script:Window.Dispatcher.BeginInvoke([Action]{ Invoke-Safely { Show-RegionDialog } }, [Windows.Threading.DispatcherPriority]::Background)
    }
}
#endregion CHANNELS

#region SCREEN
# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1400" Height="860" MinWidth="1080" MinHeight="600" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
    <DataTemplate x:Key="NowTemplate">
      <Grid Height="60">
        <Grid.ColumnDefinitions><ColumnDefinition Width="250"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="4,0,0,0">
          <Border Width="62" Height="42" CornerRadius="5" Background="{LogoBack}" Margin="0,0,12,0">
            <Image Source="{Binding Logo}" Margin="4,3" RenderOptions.BitmapScalingMode="HighQuality"/>
          </Border>
          <StackPanel VerticalAlignment="Center" Width="160">
            <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
            <TextBlock Text="{Binding Group}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </StackPanel>
        <Button Grid.Column="1" Style="{StaticResource Cell}" Tag="{Binding Now}" Margin="0,0,8,0" ToolTip="{Binding NowTip}">
          <StackPanel>
            <TextBlock Text="{Binding NowTitle}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
            <TextBlock Text="{Binding NowTime}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
            <ProgressBar Style="{StaticResource Bar}" Value="{Binding Pct, Mode=OneWay}" Maximum="100" Height="3" Margin="0,4,0,0" Visibility="{Binding BarShown}"/>
          </StackPanel>
        </Button>
        <Button Grid.Column="2" Style="{StaticResource Cell}" Tag="{Binding Next}" ToolTip="{Binding NextTip}">
          <StackPanel>
            <TextBlock Text="{Binding NextTitle}" TextTrimming="CharacterEllipsis"/>
            <TextBlock Text="{Binding NextTime}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </Button>
      </Grid>
    </DataTemplate>
    <DataTemplate x:Key="SearchTemplate">
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="170"/><ColumnDefinition Width="190"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <StackPanel>
          <TextBlock Text="{Binding DayText}" FontWeight="SemiBold"/>
          <TextBlock Text="{Binding TimeText}" Foreground="{Soft}" FontSize="12.5"/>
        </StackPanel>
        <TextBlock Grid.Column="1" Text="{Binding ChannelName}" TextTrimming="CharacterEllipsis" Margin="0,0,12,0"/>
        <StackPanel Grid.Column="2">
          <StackPanel Orientation="Horizontal">
            <TextBlock x:Name="Bell" Text="&#xE7ED;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Warn}" VerticalAlignment="Center" Margin="0,0,6,0" Visibility="Collapsed"/>
            <TextBlock Text="{Binding FullTitle}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
          <TextBlock Text="{Binding ShortDesc}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis"/>
        </StackPanel>
      </Grid>
      <DataTemplate.Triggers><DataTrigger Binding="{Binding Remind}" Value="True"><Setter TargetName="Bell" Property="Visibility" Value="Visible"/></DataTrigger></DataTemplate.Triggers>
    </DataTemplate>
    <DataTemplate x:Key="RemindTemplate">
      <DockPanel>
        <Button DockPanel.Dock="Right" Content="Remove" Style="{StaticResource Small}" Tag="{Binding Ref}" Margin="12,0,0,0" VerticalAlignment="Center" ToolTip="Take this reminder off"/>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="200"/><ColumnDefinition Width="190"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <StackPanel>
            <TextBlock Text="{Binding When}" FontWeight="SemiBold"/>
            <TextBlock Text="{Binding Kind}" Foreground="{Soft}" FontSize="12.5"/>
          </StackPanel>
          <TextBlock Grid.Column="1" Text="{Binding ChannelName}" TextTrimming="CharacterEllipsis" Margin="0,0,12,0"/>
          <TextBlock Grid.Column="2" Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
        </Grid>
      </DockPanel>
    </DataTemplate>
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnRegion">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE707;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock x:Name="TxtRegion" Text="Region..."/></StackPanel>
          </Button>
          <Button x:Name="BtnChannels" ToolTip="Pick the channels in the guide (Freeview, Freesat and Sky) and your favourites">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE7F4;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Channels..."/></StackPanel>
          </Button>
          <Button x:Name="BtnPrint" ToolTip="Print a day's listings, or save them as a web page">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE749;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Print..."/></StackPanel>
          </Button>
          <Button x:Name="BtnRefresh" Margin="0" ToolTip="Get the listings again now (they update by themselves every few hours)">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE72C;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Refresh"/></StackPanel>
          </Button>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="TV Channel Guide" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,10">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnLook" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}" ToolTip="F1"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="16,12,16,14">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="380"/></Grid.ColumnDefinitions>

      <!-- Tabs and find -->
      <DockPanel Grid.ColumnSpan="3" Margin="0,0,0,8">
        <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" IsEnabled="False" ToolTip="Empty the find box"/>
        <Grid DockPanel.Dock="Right" Width="380">
          <TextBox x:Name="TxtFind" Height="34" ToolTip="Find programmes in the next week (Ctrl+F)"/>
          <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
            <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
            <TextBlock Text="Find a programme" Foreground="{Soft}" VerticalAlignment="Center"/>
          </StackPanel>
        </Grid>
        <ListBox x:Name="LstTabs" BorderThickness="0" Background="Transparent" ItemContainerStyle="{StaticResource TabStrip}" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
          <ListBox.ItemsPanel><ItemsPanelTemplate><StackPanel Orientation="Horizontal"/></ItemsPanelTemplate></ListBox.ItemsPanel>
          <ListBox.ItemTemplate><DataTemplate>
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="{Binding Name}"/>
              <TextBlock Text="{Binding Count}" FontSize="12" FontWeight="Normal" Opacity="0.7" VerticalAlignment="Center" Margin="6,1,0,0"/>
            </StackPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>
      </DockPanel>

      <!-- Guide tools -->
      <DockPanel x:Name="ToolBar" Grid.Row="1" Margin="0,0,0,10">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <TextBlock Text="Show" Foreground="{Soft}" VerticalAlignment="Center" Margin="12,0,8,0"/>
          <ComboBox x:Name="CmbShow" Width="200" Margin="0" ToolTip="All your channels, your favourites, or one kind of channel"/>
        </StackPanel>
        <StackPanel x:Name="GuideTools" Orientation="Horizontal" VerticalAlignment="Center">
          <ListBox x:Name="LstDays" BorderThickness="0" Background="Transparent" ItemContainerStyle="{StaticResource Chip}" ScrollViewer.HorizontalScrollBarVisibility="Disabled" VerticalAlignment="Center">
            <ListBox.ItemsPanel><ItemsPanelTemplate><StackPanel Orientation="Horizontal"/></ItemsPanelTemplate></ListBox.ItemsPanel>
            <ListBox.ItemTemplate><DataTemplate><TextBlock Text="{Binding Name}"/></DataTemplate></ListBox.ItemTemplate>
          </ListBox>
          <Button x:Name="BtnNow" Content="Now" Style="{StaticResource Small}" Margin="6,0,6,0" ToolTip="Back to what's on now (Home)"/>
          <Button x:Name="BtnTime" Style="{StaticResource Small}" ToolTip="Jump to a time of day">
            <StackPanel Orientation="Horizontal"><TextBlock Text="Time"/><TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="9" VerticalAlignment="Center" Margin="6,1,0,0"/></StackPanel>
          </Button>
          <Button x:Name="BtnZoomOut" Content="&#xE738;" Style="{StaticResource Icon}" Margin="8,0,4,0" ToolTip="Narrower: more hours on the screen"/>
          <Button x:Name="BtnZoomIn" Content="&#xE710;" Style="{StaticResource Icon}" ToolTip="Wider: longer titles"/>
        </StackPanel>
      </DockPanel>

      <!-- Content -->
      <Border Grid.Row="2" Style="{StaticResource Card}" ClipToBounds="True">
        <Grid>
          <Grid x:Name="GuidePanel">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <Border x:Name="GuideHost" CornerRadius="8" ClipToBounds="True"/>
            <ScrollBar x:Name="VBar" Grid.Column="1" Orientation="Vertical" Margin="0,34,0,0"/>
            <ScrollBar x:Name="HBar" Grid.Row="1" Orientation="Horizontal" Margin="230,0,0,0"/>
          </Grid>
          <DockPanel x:Name="NowPanel" Visibility="Collapsed" Margin="8">
            <Grid DockPanel.Dock="Top" Margin="10,4,30,6">
              <Grid.ColumnDefinitions><ColumnDefinition Width="250"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <TextBlock Text="Channel" Foreground="{Soft}" FontSize="12.5"/>
              <TextBlock x:Name="TxtNowHead" Grid.Column="1" Text="On now" Foreground="{Soft}" FontSize="12.5" Margin="10,0,0,0"/>
              <TextBlock Grid.Column="2" Text="Next" Foreground="{Soft}" FontSize="12.5" Margin="18,0,0,0"/>
            </Grid>
            <ListBox x:Name="LstNow" BorderThickness="0" Background="Transparent" ItemTemplate="{StaticResource NowTemplate}" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                     VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.ScrollUnit="Pixel"/>
          </DockPanel>
          <DockPanel x:Name="SearchPanel" Visibility="Collapsed" Margin="8">
            <DockPanel DockPanel.Dock="Top" Margin="10,4,10,8">
              <CheckBox x:Name="ChkDesc" DockPanel.Dock="Right" Content="Search what they're about too" Margin="12,0,0,0" VerticalAlignment="Center"/>
              <TextBlock x:Name="TxtSearchInfo" Foreground="{Soft}" TextWrapping="Wrap" VerticalAlignment="Center"/>
            </DockPanel>
            <ListBox x:Name="LstSearch" BorderThickness="0" Background="Transparent" ItemTemplate="{StaticResource SearchTemplate}" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                     VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.ScrollUnit="Pixel"/>
          </DockPanel>
          <DockPanel x:Name="RemindPanel" Visibility="Collapsed" Margin="8">
            <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="10,4,10,8">
              <TextBlock Text="Pop up a reminder" VerticalAlignment="Center" Margin="0,0,10,0"/>
              <ComboBox x:Name="CmbMinutes" Width="150" Margin="0"/>
              <TextBlock Text="before the programme starts (while TV Channel Guide is open, even minimised)" Foreground="{Soft}" VerticalAlignment="Center" Margin="10,0,0,0"/>
            </StackPanel>
            <TextBlock x:Name="TxtNoReminders" DockPanel.Dock="Top" Margin="10,10" Foreground="{Soft}" TextWrapping="Wrap"
                       Text="No reminders yet. Click a programme, then Remind me... to have one pop up before it starts."/>
            <ListBox x:Name="LstReminders" BorderThickness="0" Background="Transparent" ItemTemplate="{StaticResource RemindTemplate}" ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
          </DockPanel>
          <Border x:Name="LoadPanel" Background="{Card}" CornerRadius="8">
          <StackPanel VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="560">
            <TextBlock Text="&#xE7F4;" FontFamily="Segoe MDL2 Assets" FontSize="40" Foreground="{Accent}" HorizontalAlignment="Center"/>
            <TextBlock Text="Getting this week's listings" FontSize="18" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,12,0,0"/>
            <TextBlock x:Name="LoadText" Foreground="{Soft}" TextWrapping="Wrap" TextAlignment="Center" Margin="0,6,0,0" Text="Starting..."/>
            <Button x:Name="BtnRetry" Content="Try again" Style="{StaticResource Accent}" HorizontalAlignment="Center" Margin="0,16,0,0" Visibility="Collapsed"/>
          </StackPanel>
          </Border>
        </Grid>
      </Border>

      <!-- Programme details -->
      <Border Grid.Column="2" Grid.Row="1" Grid.RowSpan="2" Style="{StaticResource Card}">
        <Grid Margin="16,14">
          <TextBlock x:Name="TxtPick" Foreground="{Soft}" TextWrapping="Wrap" LineHeight="21"
                     Text="Click a programme to see what it's about, set a reminder or find other showings."/>
          <ScrollViewer x:Name="DetailPanel" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
            <StackPanel Margin="0,0,6,0">
              <Border x:Name="ImgBox" CornerRadius="8" Background="{Band}" Height="194" ClipToBounds="True" Margin="0,0,0,12" Visibility="Collapsed">
                <Image x:Name="ImgProg" Stretch="UniformToFill" RenderOptions.BitmapScalingMode="HighQuality"/>
              </Border>
              <TextBlock x:Name="DtTitle" FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap"/>
              <TextBlock x:Name="DtSub" FontSize="14.5" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,2,0,0"/>
              <TextBlock x:Name="DtWhen" FontWeight="SemiBold" Margin="0,10,0,0" TextWrapping="Wrap"/>
              <TextBlock x:Name="DtChannel" Foreground="{Soft}" Margin="0,2,0,0" TextWrapping="Wrap"/>
              <TextBlock x:Name="DtFacts" Foreground="{Accent}" FontSize="12.5" Margin="0,6,0,0" TextWrapping="Wrap"/>
              <TextBlock x:Name="DtDesc" TextWrapping="Wrap" LineHeight="20" Margin="0,10,0,0"/>
              <WrapPanel Margin="0,16,0,0">
                <Button x:Name="BtnRemind" Style="{StaticResource Accent}" Margin="0,0,6,6"/>
                <Button x:Name="BtnOther" Content="Other showings" Margin="0,0,6,6" ToolTip="Search for this title in the next week"/>
              </WrapPanel>
              <WrapPanel>
                <Button x:Name="BtnFav" Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnInGuide" Content="Show in the guide" Style="{StaticResource Small}" Margin="0,0,6,6"/>
              </WrapPanel>
            </StackPanel>
          </ScrollViewer>
        </Grid>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = Get-Brush $Tone
}

function Format-Day([datetime]$T) {
    <# "today", "tomorrow" or "Thu 4 Dec", to go in the middle of a sentence. #>
    $d = [Tvg.Listings]::DayName($T)
    if ($d -in 'Today', 'Tomorrow', 'Yesterday') { return $d.ToLowerInvariant() }
    return $d
}

function Update-Summary {
    $ui = $script:UI
    if (-not $script:Channels.Count) { $ui.TxtSummary.Text = 'Free UK TV listings'; return }
    $parts = @("$($script:ShownList.Count) channels in your guide")
    $favs = @($script:ShownList | Where-Object { $_.Favourite }).Count
    if ($favs) { $parts += "$favs favourite$(if ($favs -ne 1) { 's' })" }
    $parts += "listings until $(Format-Day $script:View.End)"
    if ($script:ListingsTime) { $parts += "Freeview listings from $(Format-Day $script:ListingsTime) $($script:ListingsTime.ToString('HH:mm'))" }
    $ui.TxtSummary.Text = $parts -join '  ·  '
}

function Update-Tabs {
    $ui = $script:UI
    $search = if ($ui.TxtFind.Text.Trim() -and $ui.LstSearch.ItemsSource) { [string]@($ui.LstSearch.ItemsSource).Count } else { '' }
    $tabs = @(
        [pscustomobject]@{ Key = 'Guide'; Name = 'Guide'; Count = '' },
        [pscustomobject]@{ Key = 'Now'; Name = 'Now and next'; Count = '' },
        [pscustomobject]@{ Key = 'Search'; Name = 'Search'; Count = $search },
        [pscustomobject]@{ Key = 'Reminders'; Name = 'Reminders'; Count = $(if ($script:Reminders.Count) { [string]$script:Reminders.Count } else { '' }) })
    $script:TabsLoading = $true
    $ui.LstTabs.ItemsSource = $tabs
    $ui.LstTabs.SelectedItem = @($tabs | Where-Object { $_.Key -eq $script:Tab })[0]
    $script:TabsLoading = $false
}

function Set-Tab([string]$Key) {
    $ui = $script:UI
    if ($Key -ne 'Search' -and $Key -ne $script:Tab) { $script:LastTab = $Key }
    $script:Tab = $Key
    $ui.GuidePanel.Visibility  = if ($Key -eq 'Guide') { 'Visible' } else { 'Collapsed' }
    $ui.NowPanel.Visibility    = if ($Key -eq 'Now') { 'Visible' } else { 'Collapsed' }
    $ui.SearchPanel.Visibility = if ($Key -eq 'Search') { 'Visible' } else { 'Collapsed' }
    $ui.RemindPanel.Visibility = if ($Key -eq 'Reminders') { 'Visible' } else { 'Collapsed' }
    $ui.ToolBar.Visibility     = if ($Key -in 'Guide', 'Now') { 'Visible' } else { 'Collapsed' }
    $ui.GuideTools.Visibility  = if ($Key -eq 'Guide') { 'Visible' } else { 'Collapsed' }
    if ($Key -in 'Guide', 'Now') { $script:Settings.Tab = $Key }
    switch ($Key) {
        'Now' { Show-NowNext }
        'Search' { Show-Search }
        'Reminders' { Show-Reminders }
        'Guide' { $script:View.Focus() | Out-Null }
    }
    Update-Tabs
    Update-DetailButton
}

function Update-ShowList {
    <# Show: My channels, Favourites and each kind of channel that's in the guide. #>
    $ui = $script:UI
    $script:ShowLoading = $true
    $ui.CmbShow.Items.Clear()
    $items = @([pscustomobject]@{ Key = 'Mine'; Name = 'My channels' }, [pscustomobject]@{ Key = 'Fav'; Name = 'Favourites' })
    foreach ($g in [Tvg.Listings]::GroupOrder) { if (@($script:ShownList | Where-Object { $_.Group -eq $g }).Count) { $items += [pscustomobject]@{ Key = $g; Name = $g } } }
    foreach ($i in $items) {
        $ci = New-Object Windows.Controls.ComboBoxItem; $ci.Content = $i.Name; $ci.Tag = $i.Key
        [void]$ui.CmbShow.Items.Add($ci)
    }
    $pick = @($ui.CmbShow.Items | Where-Object { $_.Tag -eq $script:Settings.Show })[0]
    if (-not $pick) { $pick = $ui.CmbShow.Items[0]; $script:Settings.Show = 'Mine' }
    $ui.CmbShow.SelectedItem = $pick
    $script:ShowLoading = $false
}

# ---- The guide ----
function Show-Guide {
    <# Fills the grid with the channels for Show, and the day buttons. #>
    $ui = $script:UI
    $v = $script:View
    $rows = (Get-GuideRow)
    $v.Rows = $rows
    $v.Origin = [DateTime]::Today
    $end = [Tvg.Listings]::LastStop($rows)
    if ($end -gt [DateTime]::Today.AddDays(8)) { $end = [DateTime]::Today.AddDays(8) }
    $v.End = $end
    $v.Refresh()
    $days = New-Object System.Collections.Generic.List[object]
    for ($d = [DateTime]::Today; $d -lt $end; $d = $d.AddDays(1)) {
        $name = switch ([int]($d - [DateTime]::Today).TotalDays) { 0 { 'Today' } 1 { 'Tomorrow' } default { $d.ToString('ddd d', [Tvg.Listings]::UK) } }
        $days.Add([pscustomobject]@{ Name = $name; Date = $d })
    }
    $script:DaysLoading = $true
    $ui.LstDays.ItemsSource = $days
    $script:DaysLoading = $false
    Update-Bars
    if (-not $rows.Count) {
        Set-Status $(if ($script:Settings.Show -eq 'Fav') { 'No favourites yet: the star beside a channel''s name (or in Channels...) makes one.' } else { 'No channels to show: Channels... picks them.' }) 'Warn'
    }
    if ($script:Tab -eq 'Now') { Show-NowNext }
    Update-Summary
}

function Show-Now {
    $t = Get-Date
    $t = $t.Date.AddMinutes([Math]::Floor($t.TimeOfDay.TotalMinutes / 30) * 30)
    $script:View.ShowTime($t.AddMinutes(-15))
}

function Update-Bars {
    <# Keeps the scroll bars in step with the grid. #>
    $ui = $script:UI
    $v = $script:View
    $script:BarsLoading = $true
    $ui.HBar.Maximum = [Math]::Max(0, $v.ExtentW - $v.ViewW); $ui.HBar.ViewportSize = [Math]::Max(1, $v.ViewW)
    $ui.HBar.LargeChange = [Math]::Max(1, $v.ViewW * 0.8); $ui.HBar.SmallChange = 30 * $v.Px; $ui.HBar.Value = $v.HOffset
    $ui.VBar.Maximum = [Math]::Max(0, $v.ExtentH - $v.ViewH); $ui.VBar.ViewportSize = [Math]::Max(1, $v.ViewH)
    $ui.VBar.LargeChange = [Math]::Max(1, $v.ViewH * 0.9); $ui.VBar.SmallChange = $v.RowH; $ui.VBar.Value = $v.VOffset
    $ui.HBar.Margin = "$($v.NameW),0,0,0"
    $script:BarsLoading = $false
    # The day button for the day on the screen
    $day = $v.LeftTime.AddMinutes(60).Date
    $script:DaysLoading = $true
    $ui.LstDays.SelectedItem = @($ui.LstDays.ItemsSource | Where-Object { $_.Date -eq $day })[0]
    $script:DaysLoading = $false
}

function Set-Zoom([int]$Step) {
    $levels = $script:ZoomLevels
    $now = [double]$script:View.Px
    $i = [Array]::IndexOf($levels, @($levels | Sort-Object { [Math]::Abs($_ - $now) })[0])
    $i = [Math]::Max(0, [Math]::Min($levels.Count - 1, $i + $Step))
    $script:View.SetZoom($levels[$i])
    $script:Settings.Zoom = [string]$levels[$i]
    $script:UI.BtnZoomOut.IsEnabled = $i -gt 0
    $script:UI.BtnZoomIn.IsEnabled = $i -lt $levels.Count - 1
}

function Show-InGuide([Tvg.Prog]$P, [switch]$Bring) {
    if (-not $P) { return }
    if ($Bring) {
        if ($script:Window.WindowState -eq 'Minimized') { $script:Window.WindowState = 'Normal' }
        [void]$script:Window.Activate()
    }
    if (-not $script:View.Rows.Contains($P.Channel)) {
        # The channel isn't in this Show list: go back to My channels (and into the guide if it was hidden).
        $script:Settings.Show = 'Mine'
        Update-ShowList
        Show-Guide
    }
    Set-Tab 'Guide'
    $script:View.Selected = $P
    $script:View.Reveal($P)
    Show-Programme $P
}

# ---- Now and next ----
function Show-NowNext {
    $ui = $script:UI
    $now = Get-Date
    $items = foreach ($c in (Get-GuideRow)) {
        $p = $c.At($now)
        $n = $c.NextAfter($now)
        [pscustomobject]@{
            Name = $c.Name; Group = $c.Group; Logo = $c.Logo; Now = $p; Next = $n
            NowTitle = if ($p) { $p.FullTitle } elseif ($c.HasListings) { 'Nothing on' } else { 'No listings' }
            NowTime  = if ($p) { "$($p.TimeText)  ·  $($p.LeftText)" } else { '' }
            NowTip   = if ($p) { "$($p.FullTitle)`n$($p.WhenText)$(if ($p.Desc) { "`n`n" + [Tvg.Listings]::Cut($p.Desc, 240) })" } else { $null }
            Pct      = if ($p) { $p.DonePercent } else { 0 }
            BarShown = if ($p) { 'Visible' } else { 'Collapsed' }
            NextTitle = if ($n) { $n.FullTitle } else { '' }
            NextTime  = if ($n) { $n.TimeText } else { '' }
            NextTip   = if ($n) { "$($n.FullTitle)`n$($n.WhenText)$(if ($n.Desc) { "`n`n" + [Tvg.Listings]::Cut($n.Desc, 240) })" } else { $null }
        }
    }
    $keep = $ui.LstNow.Items.Count -and $ui.LstNow.IsVisible
    $sv = $null
    if ($keep) { $sv = Get-ScrollViewer $ui.LstNow }
    $off = if ($sv) { $sv.VerticalOffset } else { 0 }
    $ui.LstNow.ItemsSource = @($items)
    if ($sv) { $sv.ScrollToVerticalOffset($off) }
    $ui.TxtNowHead.Text = "On now ($($now.ToString('HH:mm')))"
    $script:NowShownAt = $now
}

function Get-ScrollViewer([Windows.DependencyObject]$Root) {
    if ($Root -is [Windows.Controls.ScrollViewer]) { return $Root }
    for ($i = 0; $i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($Root); $i++) {
        $found = Get-ScrollViewer ([Windows.Media.VisualTreeHelper]::GetChild($Root, $i))
        if ($found) { return $found }
    }
    return $null
}

# ---- Search ----
function Show-Search {
    $ui = $script:UI
    $q = $ui.TxtFind.Text.Trim()
    if (-not $q) {
        $ui.LstSearch.ItemsSource = $null
        $ui.TxtSearchInfo.Text = 'Type in the find box above to search the next week''s listings on the channels in your guide.'
        Update-Tabs
        return
    }
    $max = 400
    $res = [Tvg.Listings]::Search($script:ShownList, $q, [bool]$ui.ChkDesc.IsChecked, $max)
    $ui.LstSearch.ItemsSource = $res
    $ui.TxtSearchInfo.Text = switch ($res.Count) {
        0 { "Nothing found for `"$q`" in the next week on the channels in your guide.$(if (-not $ui.ChkDesc.IsChecked) { ' Tick the box on the right to search what they''re about too.' })" }
        1 { "1 showing of `"$q`" from now on." }
        { $_ -ge $max } { "The first $max showings of `"$q`" from now on. Add more words to narrow it down." }
        default { "$($res.Count) showings of `"$q`" from now on." }
    }
    Update-Tabs
}

# ---- Reminders tab ----
function Show-Reminders {
    $ui = $script:UI
    if (-not $ui) { return }
    $items = foreach ($r in $script:Reminders) {
        $c = $script:ByKey[$r.Channel]
        if ($r.Kind -eq 'Every') {
            $n = [Tvg.Listings]::NextShowing($c, $r.Title)
            $count = [Tvg.Listings]::CountShowings($c, $r.Title)
            [pscustomobject]@{ When = if ($n) { "Next: $($n.DayText) $($n.Start.ToString('HH:mm'))" } else { 'None in the next week' }
                Kind = "Every showing$(if ($count -gt 1) { " ($count this week)" })"; ChannelName = $r.ChannelName; Title = $r.Title; Ref = $r; Prog = $n
                Sort = if ($n) { $n.Start } else { [DateTime]::MaxValue } }
        } else {
            $t = [DateTime]::ParseExact($r.Start, 'yyyy-MM-ddTHH:mm', [Globalization.CultureInfo]::InvariantCulture)
            $p = if ($c) { $c.At($t.AddSeconds(30)) } else { $null }
            [pscustomobject]@{ When = "$([Tvg.Listings]::DayName($t)) $($t.ToString('HH:mm'))"; Kind = 'This showing'; ChannelName = $r.ChannelName; Title = $r.Title; Ref = $r; Prog = $p; Sort = $t }
        }
    }
    $ui.LstReminders.ItemsSource = @($items | Sort-Object Sort)
    $ui.TxtNoReminders.Visibility = if ($script:Reminders.Count) { 'Collapsed' } else { 'Visible' }
    Update-Tabs
}

# ---- Programme details ----
function Set-ProgImage([string]$Url) {
    $ui = $script:UI
    $ui.ImgProg.Source = $null
    $ui.ImgBox.Visibility = 'Collapsed'
    $script:ImgJob = $null
    if (-not $Url) { return }
    if ($script:ImgCache.ContainsKey($Url)) {
        $ui.ImgProg.Source = $script:ImgCache[$Url]; $ui.ImgBox.Visibility = 'Visible'; return
    }
    # Fetched in the background (with the app's own User-Agent), then shown when it arrives
    $script:ImgJob = [Tvg.Loader]::GetImage($Url)
    if (-not $script:ImgTimer) {
        $script:ImgTimer = New-Object Windows.Threading.DispatcherTimer
        $script:ImgTimer.Interval = [TimeSpan]::FromMilliseconds(120)
        $script:ImgTimer.Add_Tick({
            $j = $script:ImgJob
            if (-not $j) { $script:ImgTimer.Stop(); return }
            if (-not $j.Done) { return }
            $script:ImgTimer.Stop(); $script:ImgJob = $null
            if (-not $j.Bytes -or $j.Bytes.Length -lt 100) { return }
            try {
                $ms = New-Object IO.MemoryStream (, $j.Bytes)
                $b = New-Object Windows.Media.Imaging.BitmapImage
                $b.BeginInit(); $b.StreamSource = $ms; $b.DecodePixelWidth = 720; $b.CacheOption = 'OnLoad'; $b.EndInit(); $b.Freeze()
                $ms.Dispose()
                if ($script:ImgCache.Count -gt 40) { $script:ImgCache.Clear() }
                $script:ImgCache[$j.Url] = $b
                $script:UI.ImgProg.Source = $b; $script:UI.ImgBox.Visibility = 'Visible'
            } catch { Write-Verbose "No picture: $($_.Exception.Message)" }
        })
    }
    $script:ImgTimer.Start()
}
$script:ImgCache = @{}

function Show-Programme($P) {
    $ui = $script:UI
    $script:Current = $P
    $ui.DetailPanel.Visibility = if ($P) { 'Visible' } else { 'Collapsed' }
    $ui.TxtPick.Visibility = if ($P) { 'Collapsed' } else { 'Visible' }
    if (-not $P) { return }
    $ui.DtTitle.Text = $P.Title
    $ui.DtSub.Text = [string]$P.Sub
    $ui.DtSub.Visibility = if ($P.Sub) { 'Visible' } else { 'Collapsed' }
    $ui.DtWhen.Text = $P.WhenText
    $ui.DtChannel.Text = "$($P.Channel.Name)  ·  $($P.Channel.Group)$(if ($P.OnNow) { "  ·  on now, $($P.LeftText)" })"
    $ui.DtFacts.Text = $P.Facts
    $ui.DtFacts.Visibility = if ($P.Facts) { 'Visible' } else { 'Collapsed' }
    $ui.DtDesc.Text = if ($P.Desc) { $P.Desc } else { 'No description in the listings.' }
    Set-ProgImage $P.Image
    Update-DetailButton
}

function Update-DetailButton {
    $ui = $script:UI
    $p = $script:Current
    if (-not $p) { return }
    $over = $p.Stop -le (Get-Date)
    $ui.BtnRemind.Content = if ($p.Remind) { 'Don''t remind me' } elseif ($over) { 'Finished' } else { 'Remind me...' }
    $ui.BtnRemind.IsEnabled = $p.Remind -or -not $over
    $ui.BtnRemind.Style = $script:Window.FindResource($(if ($p.Remind) { [Windows.Controls.Button] } else { 'Accent' }))
    $ui.BtnFav.Content = if ($p.Channel.Favourite) { "Take $($p.Channel.Name) out of favourites" } else { "Make $($p.Channel.Name) a favourite" }
    $ui.BtnInGuide.Visibility = if ($script:Tab -ne 'Guide') { 'Visible' } else { 'Collapsed' }
}

function Invoke-Remind {
    $p = $script:Current
    if (-not $p) { return }
    if ($p.Remind) { Remove-ReminderFor $p; return }
    $n = [Tvg.Listings]::CountShowings($p.Channel, $p.Title)
    Show-MenuOn $script:UI.BtnRemind @(
        "Just this showing ($(Format-Day $p.Start) at $($p.Start.ToString('HH:mm')))", { Add-Reminder $script:Current 'Once' },
        "Every showing of $($p.Title) on $($p.Channel.Name)$(if ($n -gt 1) { " ($n this week)" })", { Add-Reminder $script:Current 'Every' })
}

function Switch-Favourite([Tvg.Channel]$C) {
    if (-not $C) { return }
    if ($script:Favs.Contains($C.Key)) { [void]$script:Favs.Remove($C.Key); $msg = "$($C.Name) is no longer a favourite." }
    else { [void]$script:Favs.Add($C.Key); $msg = "$($C.Name) is a favourite now: it comes first in My channels." }
    $C.Favourite = $script:Favs.Contains($C.Key)
    Save-AppSetting
    $top = $script:View.VOffset; $left = $script:View.LeftTime
    Show-Guide
    $script:View.ShowTime($left); $script:View.VOffset = $top
    Update-DetailButton
    Set-Status $msg 'Good'
}
#endregion SCREEN

#region CHANNEL-PICKER
# ---------------------------------------------------------------------------
#  Channels window: tick the channels in the guide and star the favourites
# ---------------------------------------------------------------------------
$script:ChannelsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="860" Height="720" MinWidth="640" MinHeight="480" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="20,16,20,16">
    <TextBlock DockPanel.Dock="Top" Foreground="{Soft}" TextWrapping="Wrap" Margin="2,0,0,12" LineHeight="20"
               Text="Tick the channels you want in the guide. The star makes a channel a favourite: favourites come first in My channels, and Show > Favourites lists just them."/>
    <ListBox x:Name="ChTabs" DockPanel.Dock="Top" BorderThickness="0" Background="Transparent" ItemContainerStyle="{StaticResource TabStrip}" Margin="0,0,0,8">
      <ListBox.ItemsPanel><ItemsPanelTemplate><StackPanel Orientation="Horizontal"/></ItemsPanelTemplate></ListBox.ItemsPanel>
    </ListBox>
    <Border DockPanel.Dock="Top" Style="{StaticResource Card}" Padding="12,9" Margin="0,0,0,10">
      <TextBlock x:Name="ChNote" TextWrapping="Wrap" Foreground="{Soft}" LineHeight="20"/>
    </Border>
    <DockPanel x:Name="ChRegionRow" DockPanel.Dock="Top" Margin="0,0,0,10">
      <TextBlock Text="Your region" FontWeight="SemiBold" VerticalAlignment="Center" Margin="2,0,10,0"/>
      <ComboBox x:Name="ChRegion" Width="300" ToolTip="Ticks your region's BBC One, ITV1 (or STV, UTV) and Channel 4, and unticks the other regions' versions"/>
      <TextBlock x:Name="ChRegionInfo" Foreground="{Soft}" VerticalAlignment="Center" Margin="12,0,0,0" TextTrimming="CharacterEllipsis"/>
    </DockPanel>
    <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
      <ComboBox x:Name="ChGroup" DockPanel.Dock="Right" Width="220" Margin="10,0,0,0" ToolTip="Show one kind of channel"/>
      <Grid>
        <TextBox x:Name="ChFind" Style="{StaticResource ClearBox}" Height="34" ToolTip="Show only channels with these words in their name"/>
        <TextBlock x:Name="ChFindHint" Text="Find a channel" Foreground="{Soft}" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
      </Grid>
    </DockPanel>
    <DockPanel DockPanel.Dock="Bottom" Margin="0,12,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="ChSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="ChCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <Button x:Name="ChTickAll" Content="Tick all of these" Style="{StaticResource Small}" ToolTip="Tick every channel in the list as it's shown now"/>
      <Button x:Name="ChUntickAll" Content="Untick all of these" Style="{StaticResource Small}" ToolTip="Untick every channel in the list as it's shown now"/>
      <TextBlock x:Name="ChCount" Foreground="{Soft}" VerticalAlignment="Center" Margin="8,0,0,0" TextTrimming="CharacterEllipsis"/>
    </DockPanel>
    <Border Style="{StaticResource Card}" Padding="6">
      <Grid>
        <TextBlock x:Name="ChEmpty" Foreground="{Soft}" Margin="12" TextWrapping="Wrap" Visibility="Collapsed"/>
        <ListBox x:Name="ChList" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                 VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.VirtualizationMode="Recycling" VirtualizingPanel.ScrollUnit="Pixel">
          <ListBox.ItemTemplate><DataTemplate>
            <DockPanel>
              <ToggleButton DockPanel.Dock="Right" Style="{StaticResource Star}" IsChecked="{Binding Favourite, Mode=TwoWay}" ToolTip="Favourite" VerticalAlignment="Center"/>
              <CheckBox IsChecked="{Binding Shown, Mode=TwoWay}" Margin="0" VerticalAlignment="Center">
                <StackPanel Orientation="Horizontal">
                  <Border Width="56" Height="36" CornerRadius="4" Background="{LogoBack}" Margin="0,0,12,0">
                    <Image Source="{Binding Logo}" Margin="4,3" RenderOptions.BitmapScalingMode="HighQuality"/>
                  </Border>
                  <StackPanel VerticalAlignment="Center">
                    <TextBlock Text="{Binding Name}" FontWeight="SemiBold"/>
                    <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12"/>
                  </StackPanel>
                </StackPanel>
              </CheckBox>
            </DockPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>
      </Grid>
    </Border>
  </DockPanel>
</Window>
'@

function Show-ChannelPicker {
    if (-not $script:Freeview.Count) { [void](Show-AppMessage 'The listings haven''t loaded yet. Try again in a moment.'); return }
    $w = New-XamlWindow $script:ChannelsXaml $script:Window
    $w.Title = 'Channels'
    $c = @{}
    foreach ($n in 'ChTabs', 'ChNote', 'ChRegionRow', 'ChRegion', 'ChRegionInfo', 'ChGroup', 'ChFind', 'ChFindHint', 'ChSave', 'ChCancel', 'ChTickAll', 'ChUntickAll', 'ChCount', 'ChList', 'ChEmpty') { $c[$n] = $w.FindName($n) }
    $script:Pick = $c

    $make = {
        param($list)
        $rows = New-Object 'System.Collections.ObjectModel.ObservableCollection[Tvg.PickRow]'
        foreach ($ch in ($list | Sort-Object Number, Name)) {
            $r = New-Object Tvg.PickRow
            $r.Channel = $ch
            $r.Shown = Test-ChannelShown $ch
            $r.Favourite = $script:Favs.Contains($ch.Key)
            $rows.Add($r)
        }
        return , $rows
    }
    $script:PickRows = @{ Freeview = (& $make $script:Freeview); Sky = (& $make $script:SkyAll) }
    $script:PickTab = 'Freeview'

    $script:PickNotes = @{
        Freeview = 'Freeview and Freesat listings come from the free Freeview-EPG project, updated three times a day. Pick your region below and the guide shows your local BBC One, ITV1 (or STV or UTV) and Channel 4. Radio, shopping and Irish channels start unticked: tick any you want.'
        Sky = 'These are the Sky channels that aren''t on Freeview or Freesat. Their listings come from the guide on Sky''s own website, fetched only for the channels you tick. It isn''t an official feed, so it could stop working one day; if it does, the guide says so and carries on with everything else.'
    }
    if (-not $script:SkyAll.Count) {
        $script:PickNotes.Sky = "Sky's channel list couldn't be fetched$(if ($script:SkyProblem) { " ($($script:SkyProblem))" }). The Freeview and Freesat channels still work; Refresh in the main window tries Sky again."
    }

    $count = {
        $rows = $script:PickRows[$script:PickTab]
        $view = [Windows.Data.CollectionViewSource]::GetDefaultView($script:Pick.ChList.ItemsSource)
        $shown = @($view).Count
        $ticked = @($rows | Where-Object { $_.Shown }).Count
        $favs = @($rows | Where-Object { $_.Favourite }).Count
        $script:Pick.ChCount.Text = "$ticked of $($rows.Count) ticked$(if ($favs) { ", $favs favourite$(if ($favs -ne 1) { 's' })" })$(if ($shown -ne $rows.Count) { "  ·  $shown in this list" })"
        $script:Pick.ChEmpty.Visibility = if ($shown) { 'Collapsed' } else { 'Visible' }
        $script:Pick.ChEmpty.Text = if ($rows.Count) { 'No channels match. The x in the find box empties it.' } else { 'No channels here.' }
    }
    $script:PickCount = $count

    $fill = {
        $p = $script:Pick
        $rows = $script:PickRows[$script:PickTab]
        $p.ChNote.Text = $script:PickNotes[$script:PickTab]
        $p.ChRegionRow.Visibility = if ($script:PickTab -eq 'Freeview') { 'Visible' } else { 'Collapsed' }
        $script:PickLoading = $true
        $p.ChGroup.Items.Clear()
        [void]$p.ChGroup.Items.Add('All kinds')
        foreach ($g in [Tvg.Listings]::GroupOrder) { if (@($rows | Where-Object { $_.Group -eq $g }).Count) { [void]$p.ChGroup.Items.Add($g) } }
        $p.ChGroup.SelectedIndex = 0
        $script:PickLoading = $false
        $p.ChList.ItemsSource = $rows
        $view = [Windows.Data.CollectionViewSource]::GetDefaultView($rows)
        $view.Filter = [Predicate[object]]{
            param($r)
            $pk = $script:Pick
            if ($pk.ChGroup.SelectedIndex -gt 0 -and $r.Group -ne [string]$pk.ChGroup.SelectedItem) { return $false }
            $q = $pk.ChFind.Text.Trim().ToLowerInvariant()
            if (-not $q) { return $true }
            $n = $r.Name.ToLowerInvariant()
            foreach ($word in ($q -split '\s+')) { if (-not $n.Contains($word)) { return $false } }
            return $true
        }
        & $script:PickCount
    }
    $script:PickFill = $fill

    $tabs = @([pscustomobject]@{ Key = 'Freeview'; Name = "Freeview and Freesat ($($script:Freeview.Count))" })
    # Sky's own channels only for Sky viewers (Your TV at the top switches)
    if ($script:Settings.Watch -eq 'Sky') { $tabs += [pscustomobject]@{ Key = 'Sky'; Name = "Sky ($($script:SkyAll.Count))" } }
    # Your region: ticks that region's versions of the regional channels and unticks the rest
    $script:PickLoading = $true
    [void]$c.ChRegion.Items.Add('Choose your region...')
    foreach ($r in $script:Regions.Keys) { [void]$c.ChRegion.Items.Add($r) }
    $c.ChRegion.SelectedIndex = if ($script:Settings.Region -and $script:Regions.Contains($script:Settings.Region)) { $c.ChRegion.Items.IndexOf($script:Settings.Region) } else { 0 }
    $c.ChRegionInfo.Text = if ($script:Settings.Region) { '' } else { "London's are ticked until you choose." }
    $script:PickLoading = $false
    $c.ChRegion.Add_SelectionChanged({
        if ($script:PickLoading -or $script:Pick.ChRegion.SelectedIndex -lt 1) { return }
        Invoke-Safely {
            $region = [string]$script:Pick.ChRegion.SelectedItem
            $all = Get-RegionKey ''; $mine = Get-RegionKey $region
            $on = 0
            foreach ($row in $script:PickRows.Freeview) {
                if (-not $all.Contains($row.Key)) { continue }
                $row.Shown = $mine.Contains($row.Key)
                if ($row.Shown) { $on++ }
            }
            $script:Pick.ChRegionInfo.Text = "$on regional channel$(if ($on -ne 1) { 's' }) ticked for $region."
            & $script:PickCount
        }
    })
    $c.ChTabs.DisplayMemberPath = 'Name'
    $c.ChTabs.ItemsSource = $tabs
    $c.ChTabs.SelectedIndex = 0
    & $fill
    $c.ChTabs.Add_SelectionChanged({ if ($script:Pick.ChTabs.SelectedItem) { $script:PickTab = $script:Pick.ChTabs.SelectedItem.Key; Invoke-Safely { & $script:PickFill } } })
    $refilter = { if ($script:PickLoading) { return }; [Windows.Data.CollectionViewSource]::GetDefaultView($script:Pick.ChList.ItemsSource).Refresh(); & $script:PickCount }
    $c.ChGroup.Add_SelectionChanged($refilter)
    $c.ChFind.Add_TextChanged({ $script:Pick.ChFindHint.Visibility = if ($script:Pick.ChFind.Text) { 'Collapsed' } else { 'Visible' }; [Windows.Data.CollectionViewSource]::GetDefaultView($script:Pick.ChList.ItemsSource).Refresh(); & $script:PickCount })
    $c.ChList.AddHandler([Windows.Controls.Primitives.ToggleButton]::CheckedEvent, [Windows.RoutedEventHandler]{ & $script:PickCount })
    $c.ChList.AddHandler([Windows.Controls.Primitives.ToggleButton]::UncheckedEvent, [Windows.RoutedEventHandler]{ & $script:PickCount })
    $script:PickSetAll = {
        param([bool]$On)
        foreach ($r in @([Windows.Data.CollectionViewSource]::GetDefaultView($script:Pick.ChList.ItemsSource))) { $r.Shown = $On }
        & $script:PickCount
    }
    $c.ChTickAll.Add_Click({ & $script:PickSetAll $true })
    $c.ChUntickAll.Add_Click({ & $script:PickSetAll $false })
    $c.ChCancel.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    $script:PickSaved = $false
    $c.ChSave.Add_Click({ $script:PickSaved = $true; [Windows.Window]::GetWindow($this).Close() })
    $w.Add_ContentRendered({ [void]$script:Pick.ChFind.Focus() })
    [void]$w.ShowDialog()
    if (-not $script:PickSaved) { return }

    if ($script:Pick.ChRegion.SelectedIndex -gt 0) { $script:Settings.Region = [string]$script:Pick.ChRegion.SelectedItem; Update-RegionButton }
    $skyBefore = @(Get-SkySid)
    foreach ($tab in 'Freeview', 'Sky') {
        foreach ($r in $script:PickRows[$tab]) {
            $k = $r.Key
            if ($r.Channel.DefaultShown) { if ($r.Shown) { [void]$script:Hidden.Remove($k) } else { [void]$script:Hidden.Add($k) } }
            else { if ($r.Shown) { [void]$script:Added.Add($k) } else { [void]$script:Added.Remove($k) } }
            if ($r.Favourite) { [void]$script:Favs.Add($k) } else { [void]$script:Favs.Remove($k) }
        }
    }
    Save-AppSetting
    $left = $script:View.LeftTime
    Update-ChannelState
    Update-ShowList
    Show-Guide
    $script:View.ShowTime($left)
    if ($script:Tab -eq 'Search') { Show-Search }
    $newSky = @(Get-SkySid | Where-Object { $skyBefore -notcontains $_ })
    if ($newSky.Count) { Start-Load $false; Set-Status "Getting the listings for $($newSky.Count) Sky channel$(if ($newSky.Count -ne 1) { 's' })..." }
    else { Set-Status "Saved: $($script:ShownList.Count) channels in your guide." 'Good' }
    Update-DetailButton
}
#endregion CHANNEL-PICKER

#region PRINT
# ---------------------------------------------------------------------------
#  Printing a day's listings, or saving them as a web page
# ---------------------------------------------------------------------------
$script:PrintXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="520" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock Text="Print the listings" FontSize="18" FontWeight="SemiBold"/>
    <TextBlock Style="{StaticResource Label}" Text="Day"/>
    <ComboBox x:Name="PrDay"/>
    <TextBlock Style="{StaticResource Label}" Text="Channels"/>
    <ComboBox x:Name="PrWhich"/>
    <TextBlock Style="{StaticResource Label}" Text="From"/>
    <ComboBox x:Name="PrFrom"/>
    <CheckBox x:Name="PrDesc" Content="Include what each programme is about (more pages)" Margin="0,14,0,0"/>
    <TextBlock x:Name="PrInfo" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,12,0,0"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="PrPrint" Content="Print..." Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
      <Button x:Name="PrSave" Content="Save as a web page..."/>
      <Button x:Name="PrCancel" Content="Cancel" MinWidth="80" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

$script:RegionXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="460" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock Text="Your TV" FontSize="18" FontWeight="SemiBold"/>
    <TextBlock Style="{StaticResource Label}" Text="I watch on"/>
    <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
      <RadioButton x:Name="RgFreeview" Content="Freeview or Freesat" Margin="0,0,24,0" VerticalContentAlignment="Center"/>
      <RadioButton x:Name="RgSky" Content="Sky" VerticalContentAlignment="Center"/>
    </StackPanel>
    <TextBlock x:Name="RgWatchInfo" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,6,0,0" LineHeight="20"/>
    <TextBlock Style="{StaticResource Label}" Text="My region"/>
    <TextBlock Foreground="{Soft}" TextWrapping="Wrap" Margin="0,2,0,8" LineHeight="20"
               Text="BBC One, ITV1 and Channel 4 have their own versions for each part of the country, with local news. Pick where you watch and the guide shows yours."/>
    <Border Style="{StaticResource Card}" Padding="4">
      <ListBox x:Name="RgList" Height="250" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
    </Border>
    <TextBlock x:Name="RgInfo" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,10,0,0"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
      <Button x:Name="RgOk" Content="OK" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
      <Button x:Name="RgCancel" Content="Not now" MinWidth="80" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-RegionDialog {
    <# Asks how you watch (Freeview or Sky) and your TV region: on the first start, and from the button at the top. #>
    if (-not $script:Freeview.Count) { [void](Show-AppMessage 'The listings haven''t loaded yet. Try again in a moment.'); return }
    $w = New-XamlWindow $script:RegionXaml $script:Window
    $w.Title = 'Your TV'
    $r = @{}
    foreach ($n in 'RgFreeview', 'RgSky', 'RgWatchInfo', 'RgList', 'RgInfo', 'RgOk', 'RgCancel') { $r[$n] = $w.FindName($n) }
    $script:Rg = $r
    foreach ($k in $script:Regions.Keys) { [void]$r.RgList.Items.Add($k) }
    if ($script:Settings.Region) { $r.RgList.SelectedItem = $script:Settings.Region; $r.RgList.ScrollIntoView($r.RgList.SelectedItem) }
    $r.RgInfo.Text = if ($script:Settings.Region) { "Now: $($script:Settings.Region)." } else { "Until you choose, the guide shows London's." }
    $script:RgWatchNote = {
        $script:Rg.RgWatchInfo.Text = if ($script:Rg.RgSky.IsChecked) { 'Channels in Sky''s order and numbers (101, 102 ...), and Sky''s own channels to tick in Channels... .' }
                                      else { 'Channels in Freeview''s order and numbers (1, 2, 3 ...). Freesat viewers: the channels are the same, only the numbers differ.' }
    }
    if ($script:Settings.Watch -eq 'Sky') { $r.RgSky.IsChecked = $true } else { $r.RgFreeview.IsChecked = $true }
    & $script:RgWatchNote
    $r.RgFreeview.Add_Checked({ & $script:RgWatchNote })
    $r.RgSky.Add_Checked({ & $script:RgWatchNote })
    $r.RgOk.IsEnabled = [bool]$r.RgList.SelectedItem
    $r.RgList.Add_SelectionChanged({ $script:Rg.RgOk.IsEnabled = [bool]$script:Rg.RgList.SelectedItem })
    $r.RgList.Add_MouseDoubleClick({ if ($script:Rg.RgList.SelectedItem) { $script:RgChosen = [string]$script:Rg.RgList.SelectedItem; [Windows.Window]::GetWindow($this).Close() } })
    $script:RgChosen = ''
    $r.RgOk.Add_Click({ $script:RgChosen = [string]$script:Rg.RgList.SelectedItem; [Windows.Window]::GetWindow($this).Close() })
    $r.RgCancel.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    $w.Add_ContentRendered({ [void]$script:Rg.RgList.Focus() })
    [void]$w.ShowDialog()
    if ($script:RgChosen) { Set-Region $script:RgChosen $(if ($r.RgSky.IsChecked) { 'Sky' } else { 'Freeview' }) }
}

function Set-Region([string]$Region, [string]$Watch = $script:Settings.Watch) {
    <# Ticks the region's versions of the regional channels, unticks the other regions', and switches Freeview/Sky. #>
    $all = Get-RegionKey ''; $mine = Get-RegionKey $Region
    foreach ($k in $all) {
        $c = $script:ByKey[$k]
        if (-not $c) { continue }
        $want = $mine.Contains($k)
        if ($c.DefaultShown) { if ($want) { [void]$script:Hidden.Remove($k) } else { [void]$script:Hidden.Add($k) } }
        else { if ($want) { [void]$script:Added.Add($k) } else { [void]$script:Added.Remove($k) } }
    }
    $skyBefore = @(Get-SkySid)
    $script:Settings.Region = $Region
    $script:Settings.Watch = $Watch
    Save-AppSetting
    $left = $script:View.LeftTime
    Update-ChannelState
    Update-ShowList
    Show-Guide
    $script:View.ShowTime($left)
    if ($script:Tab -eq 'Search') { Show-Search }
    if ($script:Tab -eq 'Now') { Show-NowNext }
    Update-RegionButton
    Set-Status "Your TV: $Region on $(if ($Watch -eq 'Sky') { 'Sky' } else { 'Freeview' }). The guide shows its BBC One, ITV1 and Channel 4." 'Good'
    $newSky = @(Get-SkySid | Where-Object { $skyBefore -notcontains $_ })
    if ($newSky.Count) { Start-Load $false; Set-Status "Getting the listings for $($newSky.Count) Sky channel$(if ($newSky.Count -ne 1) { 's' })..." }
}

function Update-RegionButton {
    $watch = if ($script:Settings.Watch -eq 'Sky') { 'Sky' } else { 'Freeview' }
    $script:UI.TxtRegion.Text = if ($script:Settings.Region) { "$($script:Settings.Region -replace ' \(.*\)$', '')  ·  $watch" } else { "Your TV...  ·  $watch" }
    $script:UI.BtnRegion.ToolTip = "How you watch and your TV region$(if ($script:Settings.Region) { ": $($script:Settings.Region) on $watch" }). Click to change them."
}

function Get-PrintList([datetime]$Day, [int]$FromHour, [bool]$FavsOnly) {
    <# The channels and programmes for a printed listing. The evening runs on to 02:00, as in a paper. #>
    $from = $Day.AddHours($FromHour)
    $to = if ($FromHour -ge 18) { $Day.AddDays(1).AddHours(2) } else { $Day.AddDays(1) }
    $chans = if ($FavsOnly) { @((Get-GuideRow) | Where-Object { $_.Favourite }) } else { @(Get-GuideRow) }
    if ($FavsOnly -and -not $chans.Count) { $chans = @($script:ShownList | Where-Object { $_.Favourite } | Sort-Object Number, Name) }
    foreach ($c in $chans) {
        $progs = New-Object System.Collections.Generic.List[object]
        for ($i = $c.IndexAt($from); $i -lt $c.Progs.Count -and $c.Progs[$i].Start -lt $to; $i++) { $progs.Add($c.Progs[$i]) }
        if ($progs.Count) { [pscustomobject]@{ Channel = $c; Progs = $progs } }
    }
}

function New-ListingDocument($List, [string]$Heading, [string]$SubHeading, [bool]$WithDesc) {
    $doc = New-Object Windows.Documents.FlowDocument
    $doc.FontFamily = New-Object Windows.Media.FontFamily 'Segoe UI'
    $doc.FontSize = 10.5
    $doc.Foreground = [Windows.Media.Brushes]::Black
    $doc.Background = [Windows.Media.Brushes]::White
    $doc.PagePadding = New-Object Windows.Thickness 48
    $doc.ColumnGap = 26
    $doc.ColumnRuleWidth = 0.75
    $doc.ColumnRuleBrush = [Windows.Media.Brushes]::LightGray
    $grey = $script:BrushConv.ConvertFromString('#555555')
    $h = New-Object Windows.Documents.Paragraph (New-Object Windows.Documents.Run $Heading)
    $h.FontSize = 17; $h.FontWeight = 'SemiBold'; $h.Margin = '0,0,0,2'
    $doc.Blocks.Add($h)
    $s = New-Object Windows.Documents.Paragraph (New-Object Windows.Documents.Run $SubHeading)
    $s.Foreground = $grey; $s.Margin = '0,0,0,10'
    $doc.Blocks.Add($s)
    foreach ($item in $List) {
        $ch = New-Object Windows.Documents.Paragraph (New-Object Windows.Documents.Run $item.Channel.Name)
        $ch.FontSize = 13; $ch.FontWeight = 'Bold'; $ch.Margin = '0,10,0,3'; $ch.KeepWithNext = $true
        $ch.BorderBrush = [Windows.Media.Brushes]::Black; $ch.BorderThickness = '0,0,0,1'
        $doc.Blocks.Add($ch)
        foreach ($p in $item.Progs) {
            $para = New-Object Windows.Documents.Paragraph
            $para.Margin = '0,0,0,3'; $para.TextIndent = -40; $para.Padding = '40,0,0,0'
            $t = New-Object Windows.Documents.Run ($p.Start.ToString('HH:mm') + '  '); $t.FontWeight = 'SemiBold'
            $para.Inlines.Add($t)
            $title = New-Object Windows.Documents.Run $p.Title; $title.FontWeight = 'SemiBold'
            $para.Inlines.Add($title)
            $extra = @($p.Sub, $(if ($p.IsNew) { 'New' }), $(if ($p.Remind) { 'Reminder set' })) | Where-Object { $_ }
            if ($extra.Count) { $x = New-Object Windows.Documents.Run (': ' + ($extra -join ', ')); $para.Inlines.Add($x) }
            if ($WithDesc -and $p.Desc) {
                $para.Inlines.Add((New-Object Windows.Documents.LineBreak))
                $d = New-Object Windows.Documents.Run ([Tvg.Listings]::Cut($p.Desc, 220)); $d.Foreground = $grey; $d.FontSize = 9.5
                $para.Inlines.Add($d)
            }
            $doc.Blocks.Add($para)
        }
    }
    return $doc
}

function ConvertTo-ListingHtml($List, [string]$Heading, [string]$SubHeading, [bool]$WithDesc) {
    $e = { param($s) [Net.WebUtility]::HtmlEncode([string]$s) }
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append("<!doctype html>`n<html lang=`"en-GB`"><head><meta charset=`"utf-8`"><meta name=`"viewport`" content=`"width=device-width, initial-scale=1`"><title>$(& $e $Heading)</title>`n")
    [void]$sb.Append('<style>body{font:14px/1.45 "Segoe UI",Arial,sans-serif;color:#1b2030;margin:28px auto;max-width:1100px;padding:0 18px}h1{font-size:24px;margin:0}p.sub{color:#5a6378;margin:2px 0 18px}main{columns:2 420px;column-gap:34px;column-rule:1px solid #ddd}section{break-inside:avoid-column;margin:0 0 16px}h2{font-size:16px;border-bottom:1px solid #1b2030;margin:0 0 6px;padding-bottom:2px}div.p{margin:0 0 5px;padding-left:46px;text-indent:-46px}b.t{display:inline-block;width:46px;text-indent:0}span.d{display:block;color:#5a6378;font-size:12.5px;text-indent:0}span.x{color:#5a6378}footer{color:#8a90a2;font-size:12px;margin-top:20px}@media print{body{margin:0;max-width:none}footer{display:none}}</style></head><body>' + "`n")
    [void]$sb.Append("<h1>$(& $e $Heading)</h1><p class=`"sub`">$(& $e $SubHeading)</p>`n<main>`n")
    foreach ($item in $List) {
        [void]$sb.Append("<section><h2>$(& $e $item.Channel.Name)</h2>`n")
        foreach ($p in $item.Progs) {
            $extra = @($p.Sub, $(if ($p.IsNew) { 'New' })) | Where-Object { $_ }
            [void]$sb.Append("<div class=`"p`"><b class=`"t`">$($p.Start.ToString('HH:mm'))</b><b>$(& $e $p.Title)</b>")
            if ($extra.Count) { [void]$sb.Append("<span class=`"x`">: $(& $e ($extra -join ', '))</span>") }
            if ($WithDesc -and $p.Desc) { [void]$sb.Append("<span class=`"d`">$(& $e ([Tvg.Listings]::Cut($p.Desc, 220)))</span>") }
            [void]$sb.Append("</div>`n")
        }
        [void]$sb.Append("</section>`n")
    }
    [void]$sb.Append("</main><footer>Made with $script:AppName $script:AppVersion. Listings from Freeview-EPG and Sky's online guide, for personal use.</footer></body></html>`n")
    return $sb.ToString()
}

function Show-PrintDialog {
    if (-not $script:Channels.Count) { [void](Show-AppMessage 'The listings haven''t loaded yet. Try again in a moment.'); return }
    $w = New-XamlWindow $script:PrintXaml $script:Window
    $w.Title = 'Print'
    $p = @{}
    foreach ($n in 'PrDay', 'PrWhich', 'PrFrom', 'PrDesc', 'PrInfo', 'PrPrint', 'PrSave', 'PrCancel') { $p[$n] = $w.FindName($n) }
    $script:Pr = $p
    foreach ($d in @($script:UI.LstDays.ItemsSource)) {
        $ci = New-Object Windows.Controls.ComboBoxItem; $ci.Content = "$($d.Name)$(if ($d.Name -notmatch '\d') { ' (' + $d.Date.ToString('ddd d MMM', [Tvg.Listings]::UK) + ')' })"; $ci.Tag = $d.Date
        [void]$p.PrDay.Items.Add($ci)
    }
    $leftDay = $script:View.LeftTime.AddMinutes(60).Date
    $p.PrDay.SelectedItem = @($p.PrDay.Items | Where-Object { $_.Tag -eq $leftDay })[0]
    if (-not $p.PrDay.SelectedItem) { $p.PrDay.SelectedIndex = 0 }
    $favCount = @($script:ShownList | Where-Object { $_.Favourite }).Count
    $rows = (Get-GuideRow).Count
    $showName = [string]$script:UI.CmbShow.SelectedItem.Content
    foreach ($o in @(@('Fav', "My favourites ($favCount)"), @('Show', "$showName, as in the guide ($rows)"))) {
        $ci = New-Object Windows.Controls.ComboBoxItem; $ci.Content = $o[1]; $ci.Tag = $o[0]; $ci.IsEnabled = $o[0] -ne 'Fav' -or $favCount -gt 0
        [void]$p.PrWhich.Items.Add($ci)
    }
    $p.PrWhich.SelectedIndex = if ($favCount) { 0 } else { 1 }
    foreach ($o in @(@(0, 'The whole day'), @(6, 'The morning (from 06:00)'), @(12, 'The afternoon (from 12:00)'), @(18, 'The evening (from 18:00)'))) {
        $ci = New-Object Windows.Controls.ComboBoxItem; $ci.Content = $o[1]; $ci.Tag = $o[0]
        [void]$p.PrFrom.Items.Add($ci)
    }
    $p.PrFrom.SelectedIndex = 3
    $p.PrInfo.Text = 'Prints in two columns, channel by channel, ready for the fridge. The evening runs on to 02:00 like a paper''s listings.'
    $script:PrAction = ''
    $p.PrPrint.Add_Click({ $script:PrAction = 'Print'; [Windows.Window]::GetWindow($this).Close() })
    $p.PrSave.Add_Click({ $script:PrAction = 'Save'; [Windows.Window]::GetWindow($this).Close() })
    $p.PrCancel.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    if (-not $script:PrAction) { return }

    $day = [datetime]$p.PrDay.SelectedItem.Tag
    $fromHour = [int]$p.PrFrom.SelectedItem.Tag
    $favsOnly = $p.PrWhich.SelectedItem.Tag -eq 'Fav'
    $withDesc = [bool]$p.PrDesc.IsChecked
    $list = @(Get-PrintList $day $fromHour $favsOnly)
    if (-not $list.Count) { [void](Show-AppMessage 'There are no listings for that day and time on those channels.' 'Print'); return }
    $heading = "TV listings: $($day.ToString('dddd d MMMM yyyy', [Tvg.Listings]::UK))"
    $sub = "$(if ($favsOnly) { 'My favourite channels' } else { $showName })  ·  $([string]$p.PrFrom.SelectedItem.Content)"
    Out-Listing -List $list -Heading $heading -SubHeading $sub -WithDesc $withDesc -Action $script:PrAction -Day $day
}

function Out-Listing($List, [string]$Heading, [string]$SubHeading, [bool]$WithDesc, [string]$Action, [datetime]$Day) {
    if ($Action -eq 'Save') {
        $dlg = New-Object Microsoft.Win32.SaveFileDialog
        $dlg.Title = 'Save the listings as a web page'
        $dlg.Filter = 'Web page (*.html)|*.html'
        $dlg.FileName = "TV listings $($Day.ToString('yyyy-MM-dd')).html"
        $dlg.InitialDirectory = [Environment]::GetFolderPath('MyDocuments')
        if (-not $dlg.ShowDialog($script:Window)) { return }
        [IO.File]::WriteAllText($dlg.FileName, (ConvertTo-ListingHtml $List $Heading $SubHeading $WithDesc), (New-Object Text.UTF8Encoding $false))
        Set-Status "Saved $($dlg.FileName)" 'Good'
        if (Show-AppMessage "Saved the listings as a web page:`n$($dlg.FileName)" 'Saved' 'Open it' 'Close') { Start-Process $dlg.FileName }
        return
    }
    $pd = New-Object Windows.Controls.PrintDialog
    if (-not $pd.ShowDialog()) { return }
    $doc = New-ListingDocument $List $Heading $SubHeading $WithDesc
    $doc.PageWidth = $pd.PrintableAreaWidth
    $doc.PageHeight = $pd.PrintableAreaHeight
    $doc.ColumnWidth = ($pd.PrintableAreaWidth - 96 - $doc.ColumnGap) / 2
    $pd.PrintDocument(([Windows.Documents.IDocumentPaginatorSource]$doc).DocumentPaginator, $Heading)
    Set-Status "Sent $Heading to the printer." 'Good'
}
#endregion PRINT

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
foreach ($v in 'MessageXaml', 'AboutXaml', 'PopupXaml', 'ChannelsXaml', 'PrintXaml', 'RegionXaml') { Set-Variable -Scope Script -Name $v -Value ((Get-Variable -Scope Script -Name $v).Value.Replace('STYLES', $script:Styles)) }
try {
    $window = New-XamlWindow $mainXaml.Replace('STYLES', $script:Styles)
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, [Math]::Max(1400, $area.Width * 0.8))
    $window.Height = [Math]::Min($area.Height, [Math]::Max(860, $area.Height * 0.86))
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge 900 -and $ht -ge 500 -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    $zoom = [Math]::Max(1.0, [Math]::Min(1.3, $area.Width / 1900.0))
    if ($zoom -gt 1.01) { $window.FindName('Root').LayoutTransform = New-Object Windows.Media.ScaleTransform $zoom, $zoom }
    # The whole .ico (every size), so Windows picks a sharp, full-size taskbar icon instead of stretching the 16 px one
    $icoPath = Join-Path $script:AssetsDir 'TV-Channel-Guide.ico'
    if (Test-Path -LiteralPath $icoPath) {
        try { $window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri $icoPath), [Windows.Media.Imaging.BitmapCreateOptions]::None, [Windows.Media.Imaging.BitmapCacheOption]::OnLoad) }
        catch { $icon = Get-AssetImage 'TV-Channel-Guide.ico'; if ($icon) { $window.Icon = $icon } }
    }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnRegion', 'TxtRegion', 'BtnChannels', 'BtnPrint', 'BtnRefresh', 'BtnLook', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'BtnClearFind', 'TxtFind', 'TxtFindHint',
                   'LstTabs', 'ToolBar', 'CmbShow', 'GuideTools', 'LstDays', 'BtnNow', 'BtnTime', 'BtnZoomOut', 'BtnZoomIn', 'GuidePanel', 'GuideHost', 'VBar', 'HBar',
                   'NowPanel', 'TxtNowHead', 'LstNow', 'SearchPanel', 'ChkDesc', 'TxtSearchInfo', 'LstSearch', 'RemindPanel', 'CmbMinutes', 'TxtNoReminders', 'LstReminders',
                   'LoadPanel', 'LoadText', 'BtnRetry', 'TxtPick', 'DetailPanel', 'ImgBox', 'ImgProg', 'DtTitle', 'DtSub', 'DtWhen', 'DtChannel', 'DtFacts', 'DtDesc',
                   'BtnRemind', 'BtnOther', 'BtnFav', 'BtnInGuide') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'TV-Channel-Guide.png'

    # The grid
    $view = New-Object Tvg.GuideView
    foreach ($k in @{ PageB = 'Page'; CardB = 'Card'; LineB = 'Line'; InkB = 'Ink'; SoftB = 'Soft'; AccentB = 'Accent'; HoverB = 'Hover'; SelectB = 'Select'
                      NowB = 'Now'; BandB = 'Band'; BadB = 'Bad'; WarnB = 'Warn'; GoldB = 'Gold'; LogoB = 'LogoBack' }.GetEnumerator()) { $view.($k.Key) = Get-Brush $k.Value }
    $px = 5.0; [void][double]::TryParse($script:Settings.Zoom, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$px)
    $view.Px = [Math]::Max(3, [Math]::Min(8, $px))
    $ui.GuideHost.Child = $view
    $script:View = $view
    Set-Zoom 0
    $view.Add_ViewChanged({ Update-Bars })
    $view.Add_ProgClicked({ param($s, $e) Invoke-Safely { Show-Programme $e.Prog } })
    $view.Add_StarClicked({ param($s, $e) Invoke-Safely { Switch-Favourite $e.Channel } })
    $ui.HBar.Add_ValueChanged({ if (-not $script:BarsLoading) { $script:View.HOffset = $script:UI.HBar.Value } })
    $ui.VBar.Add_ValueChanged({ if (-not $script:BarsLoading) { $script:View.VOffset = $script:UI.VBar.Value } })

    # Timers: background jobs, the clock (reminders, the now line) and the find box
    $script:JobTimer = New-Object Windows.Threading.DispatcherTimer
    $script:JobTimer.Interval = [TimeSpan]::FromMilliseconds(200)
    $script:JobTimer.Add_Tick({ Invoke-Safely { Update-Job } })
    $script:ClockTimer = New-Object Windows.Threading.DispatcherTimer
    $script:ClockTimer.Interval = [TimeSpan]::FromSeconds(20)
    $script:ClockTimer.Add_Tick({
            Invoke-Safely {
                Test-Reminder
                $script:View.InvalidateVisual()
                if ($script:Tab -eq 'Now' -and $script:NowShownAt -and ((Get-Date) - $script:NowShownAt).TotalSeconds -ge 55) { Show-NowNext }
                if ($script:Channels.Count -and $script:View.Origin -ne [DateTime]::Today) { $left = $script:View.LeftTime; Show-Guide; $script:View.ShowTime($left) }
                if (-not $script:Job -and $script:LastLoad -and ((Get-Date) - $script:LastLoad).TotalHours -ge 8) { Start-Load $false }
            }
        })
    $script:FindTimer = New-Object Windows.Threading.DispatcherTimer
    $script:FindTimer.Interval = [TimeSpan]::FromMilliseconds(300)
    $script:FindTimer.Add_Tick({ $script:FindTimer.Stop(); Invoke-Safely { Show-Search } })

    # Header and footer
    $setLook = { $ui.BtnLook.Content = switch ($script:Settings.Look) { 'Dark' { 'Look: Dark' } 'System' { 'Look: Auto' } default { 'Look: Light' } } }
    & $setLook
    $ui.BtnLook.ToolTip = 'Light, dark, or the same as Windows. Used the next time the app starts.'
    $ui.BtnLook.Add_Click({
            $script:Settings.Look = switch ($script:Settings.Look) { 'Light' { 'Dark' } 'Dark' { 'System' } default { 'Light' } }
            Save-AppSetting; & $setLook
            Set-Status 'Look saved. It is used the next time the app starts.'
        })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })
    $ui.BtnChannels.Add_Click({ Invoke-Safely { Show-ChannelPicker } })
    $ui.BtnRegion.Add_Click({ Invoke-Safely { Show-RegionDialog } })
    Update-RegionButton
    $ui.BtnPrint.Add_Click({ Invoke-Safely { Show-PrintDialog } })
    $ui.BtnRefresh.Add_Click({ Invoke-Safely { Start-Load $true } })
    $ui.BtnRetry.Add_Click({ $ui.BtnRetry.Visibility = 'Collapsed'; $ui.LoadText.Text = 'Trying again...'; Invoke-Safely { Start-Load $true } })

    # Tabs, find and Show
    $ui.LstTabs.Add_SelectionChanged({ if ($script:TabsLoading -or -not $ui.LstTabs.SelectedItem) { return }; Invoke-Safely { Set-Tab $ui.LstTabs.SelectedItem.Key } })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Text = ''; $ui.TxtFind.Focus() | Out-Null })
    $ui.TxtFind.Add_TextChanged({
            $has = [bool]$ui.TxtFind.Text
            $ui.BtnClearFind.IsEnabled = $has
            $ui.TxtFindHint.Visibility = if ($has) { 'Collapsed' } else { 'Visible' }
            if ($has -and $script:Tab -ne 'Search') { Set-Tab 'Search' }
            elseif (-not $has -and $script:Tab -eq 'Search') { Set-Tab $(if ($script:LastTab) { $script:LastTab } else { 'Guide' }) }
            $script:FindTimer.Stop(); $script:FindTimer.Start()
        })
    $ui.ChkDesc.IsChecked = $script:Settings.SearchDesc -eq 'True'
    $ui.ChkDesc.Add_Click({ $script:Settings.SearchDesc = [string][bool]$ui.ChkDesc.IsChecked; Invoke-Safely { Show-Search } })
    $ui.CmbShow.Add_SelectionChanged({
            if ($script:ShowLoading -or -not $ui.CmbShow.SelectedItem) { return }
            $script:Settings.Show = [string]$ui.CmbShow.SelectedItem.Tag
            Invoke-Safely { $left = $script:View.LeftTime; Show-Guide; $script:View.ShowTime($left); $script:View.VOffset = 0 }
        })

    # Guide tools
    $ui.LstDays.Add_SelectionChanged({
            if ($script:DaysLoading -or -not $ui.LstDays.SelectedItem) { return }
            $left = $script:View.LeftTime
            $script:View.ShowTime($ui.LstDays.SelectedItem.Date.Add($left.TimeOfDay))
        })
    $ui.BtnNow.Add_Click({ Show-Now; $script:View.Focus() | Out-Null })
    $ui.BtnTime.Add_Click({
            $items = @()
            foreach ($hh in 6, 9, 12, 15, 18, 19, 20, 21, 22, 23) {
                $label = switch ($hh) { 6 { '06:00  Morning' } 12 { '12:00  Midday' } 18 { '18:00  Evening' } default { '{0:00}:00' -f $hh } }
                $items += $label
                $items += [scriptblock]::Create("`$d = `$script:View.LeftTime.AddMinutes(60).Date; `$script:View.ShowTime(`$d.AddHours($hh))")
            }
            Show-MenuOn $ui.BtnTime $items
        })
    $ui.BtnZoomOut.Add_Click({ Set-Zoom -1 })
    $ui.BtnZoomIn.Add_Click({ Set-Zoom 1 })

    # Lists
    $ui.LstNow.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
            param($s, $e)
            $b = $e.OriginalSource
            if ($b -is [Windows.Controls.Button] -and $b.Tag -is [Tvg.Prog]) { Invoke-Safely { Show-Programme $b.Tag } }
        })
    $ui.LstSearch.Add_SelectionChanged({ if ($ui.LstSearch.SelectedItem) { Invoke-Safely { Show-Programme $ui.LstSearch.SelectedItem } } })
    $ui.LstSearch.Add_MouseDoubleClick({ if ($ui.LstSearch.SelectedItem) { Invoke-Safely { Show-InGuide $ui.LstSearch.SelectedItem } } })
    $ui.LstReminders.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
            param($s, $e)
            $b = $e.OriginalSource
            if ($b -is [Windows.Controls.Button] -and $b.Tag) {
                $r = $b.Tag
                [void]$script:Reminders.Remove($r)
                Invoke-Safely { Update-AfterReminder "Reminder for $($r.Title) removed." }
            }
        })
    $ui.LstReminders.Add_SelectionChanged({ $it = $ui.LstReminders.SelectedItem; if ($it -and $it.Prog) { Invoke-Safely { Show-Programme $it.Prog } } })
    foreach ($m in 2, 5, 10, 15, 30) {
        $ci = New-Object Windows.Controls.ComboBoxItem; $ci.Content = "$m minutes"; $ci.Tag = [string]$m
        [void]$ui.CmbMinutes.Items.Add($ci)
    }
    $ui.CmbMinutes.SelectedItem = @($ui.CmbMinutes.Items | Where-Object { $_.Tag -eq $script:Settings.RemindMinutes })[0]
    if (-not $ui.CmbMinutes.SelectedItem) { $ui.CmbMinutes.SelectedIndex = 1 }
    $ui.CmbMinutes.Add_SelectionChanged({ $script:Settings.RemindMinutes = [string]$ui.CmbMinutes.SelectedItem.Tag; Save-AppSetting })

    # Details
    $ui.BtnRemind.Add_Click({ Invoke-Safely { Invoke-Remind } })
    $ui.BtnOther.Add_Click({ if ($script:Current) { $ui.TxtFind.Text = $script:Current.Title; $script:FindTimer.Stop(); Invoke-Safely { Show-Search } } })
    $ui.BtnFav.Add_Click({ if ($script:Current) { Invoke-Safely { Switch-Favourite $script:Current.Channel } } })
    $ui.BtnInGuide.Add_Click({ if ($script:Current) { Invoke-Safely { Show-InGuide $script:Current } } })

    $window.Add_PreviewKeyDown({
            param($s, $e)
            $ctrl = [Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Control
            if ($ctrl -and $e.Key -eq 'F') { $e.Handled = $true; $ui.TxtFind.Focus() | Out-Null; $ui.TxtFind.SelectAll() }
            elseif ($ctrl -and $e.Key -eq 'P') { $e.Handled = $true; Invoke-Safely { Show-PrintDialog } }
            elseif ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help }
            elseif ($e.Key -eq 'F5') { $e.Handled = $true; Invoke-Safely { Start-Load $true } }
            elseif ($e.Key -eq 'Home' -and $script:Tab -eq 'Guide' -and -not ($e.OriginalSource -is [Windows.Controls.TextBox])) { $e.Handled = $true; Show-Now }
            elseif ($e.Key -eq 'Escape' -and $ui.TxtFind.IsKeyboardFocusWithin -and $ui.TxtFind.Text) { $e.Handled = $true; $ui.TxtFind.Text = '' }
        })

    $script:Tab = if ($script:Settings.Tab -eq 'Now') { 'Now' } else { 'Guide' }
    $script:LastTab = $script:Tab
    $window.Add_ContentRendered({
            Invoke-Safely {
                Read-Reminder
                Set-Tab $script:Tab
                Update-Summary
                Start-Load $false
                $script:ClockTimer.Start()
            }
        })
    $window.Add_Closing({
            $b = $window.RestoreBounds
            if ($b.Width -gt 0 -and $b.Height -gt 0) {
                $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            }
            Save-AppSetting
            foreach ($t in $script:JobTimer, $script:ClockTimer, $script:FindTimer) { $t.Stop() }
        })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
