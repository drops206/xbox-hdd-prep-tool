<#
Xbox One HDD Tool (WinForms, PowerShell)

Requirements:
- Run as Administrator
- Windows PowerShell / PowerShell 7 on Windows
- Internet access only when gdisk64.exe is missing and must be downloaded

This tool can:
- Create Xbox One layouts (500GB / 1TB / 2TB / Custom)
- Copy OSU1 payload from OSU1.zip to A/B/updater layout
- Repair bootanimation (OG/S and X profiles)
#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = "Stop"

# Auto-relaunch hidden so only GUI window stays visible.
if ($Host.Name -eq "ConsoleHost" -and -not $env:XBOX_HDD_GUI_HIDDEN -and $PSCommandPath) {
    $escapedPath = $PSCommandPath.Replace("'", "''")
    $cmd = "`$env:XBOX_HDD_GUI_HIDDEN='1'; & '$escapedPath'"
    Start-Process -FilePath "powershell.exe" -ArgumentList @(
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-WindowStyle", "Hidden",
        "-Command", $cmd
    ) -WindowStyle Hidden
    exit
}

# Xbox constants
$TEMP_SIZE = 44023414784L
$SUPPORT_SIZE = 42949672960L
$UPDATE_SIZE = 12884901888L
$UPDATE2_SIZE = 7516192768L
$MIN_CUSTOM_USER_SIZE = 50GB

$DISK_GUID_500 = "A2344BDB-D6DE-4766-9EB5-4109A12228E5"
$DISK_GUID_1TB = "25E8A1B2-0B2A-4474-93FA-35B847D97EE5"
$DISK_GUID_2TB = "5B114955-4A1C-45C4-86DC-D95070008139"

$PART_GUID_1 = "B3727DA5-A3AC-4B3D-9FD6-2EA54441011B" # Temp Content
$PART_GUID_2 = "869BB5E0-3356-4BE6-85F7-29323A675CC7" # User Content
$PART_GUID_3 = "C90D7A47-CCB9-4CBA-8C66-0459F6B85724" # System Support
$PART_GUID_4 = "9A056AD7-32ED-4141-AEB1-AFB9BD5565DC" # System Update
$PART_GUID_5 = "24B2197C-9D01-45F9-A8E1-DBBCFA161EB2" # System Update 2

$SCRIPT_DIR = Split-Path -Parent $MyInvocation.MyCommand.Path
$DEFAULT_GDISK = Join-Path $SCRIPT_DIR "gdisk64.exe"
$GDISK_DOWNLOAD_URL = "https://sourceforge.net/projects/gptfdisk/files/gptfdisk/1.0.10/gdisk-binaries/gdisk-windows-1.0.10.zip/download"
$DEFAULT_BOOTANIM_OGS = "C:\Xbox\bootanim_og.dat"
$DEFAULT_BOOTANIM_X   = "C:\Xbox\bootanim_x.dat"
$OSU1_URL = "https://www.xbox.com/xboxone/osu1"

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-Log([System.Windows.Forms.TextBox]$tb, [string]$msg) {
    $stamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $tb.AppendText("[$stamp] $msg`r`n")
}

function Get-TargetDisks {
    Get-Disk | Where-Object { -not $_.IsSystem -and -not $_.IsBoot } | Sort-Object Number
}

function Build-GdiskScript([string]$path, [string]$diskGuid) {
    @(
        "x"
        "g"
        $diskGuid
        "c"; "1"; $PART_GUID_1
        "c"; "2"; $PART_GUID_2
        "c"; "3"; $PART_GUID_3
        "c"; "4"; $PART_GUID_4
        "c"; "5"; $PART_GUID_5
        "w"
        "y"
    ) | Set-Content -LiteralPath $path -Encoding ascii
}

function Set-XboxGuids([int]$diskNum, [string]$diskGuid, [string]$gdiskPath) {
    if (!(Test-Path -LiteralPath $gdiskPath)) {
        throw "gdisk not found: $gdiskPath"
    }
    $gds = Join-Path $env:TEMP "xbox_gdisk_gui.txt"
    Build-GdiskScript -path $gds -diskGuid $diskGuid
    $run = "`"$gdiskPath`" \\.\physicaldrive$diskNum < `"$gds`""
    cmd /c $run | Out-Null
}

function Download-AndInstall-Gdisk {
    param([System.Windows.Forms.TextBox]$LogBox)
    $zip = Join-Path $env:TEMP ("gdisk_download_" + [guid]::NewGuid().ToString("N") + ".zip")
    $extract = Join-Path $env:TEMP ("gdisk_extract_" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $extract | Out-Null

    Write-Log $LogBox "Downloading gdisk from SourceForge..."
    Invoke-WebRequest -Uri $GDISK_DOWNLOAD_URL -OutFile $zip -UseBasicParsing
    Expand-Archive -LiteralPath $zip -DestinationPath $extract -Force

    $gdisk = Get-ChildItem -LiteralPath $extract -Recurse -File -Filter "gdisk64.exe" | Select-Object -First 1
    if (-not $gdisk) { throw "Downloaded package does not contain gdisk64.exe" }

    Copy-Item -LiteralPath $gdisk.FullName -Destination $DEFAULT_GDISK -Force
    Write-Log $LogBox "gdisk installed: $DEFAULT_GDISK"
    return $DEFAULT_GDISK
}

function Resolve-GdiskPath {
    param([System.Windows.Forms.TextBox]$LogBox)
    if (Test-Path -LiteralPath $DEFAULT_GDISK) {
        return $DEFAULT_GDISK
    }

    $msg = "gdisk64.exe not found.`r`n`r`nDownload automatically from Internet now?"
    $res = [System.Windows.Forms.MessageBox]::Show(
        $msg,
        "Xbox One HDD Tool",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question
    )
    if ($res -ne [System.Windows.Forms.DialogResult]::Yes) {
        throw "gdisk64.exe is required."
    }

    return Download-AndInstall-Gdisk -LogBox $LogBox
}

function Get-FreeDriveLetter {
    $used = (Get-Volume | Where-Object DriveLetter | Select-Object -ExpandProperty DriveLetter)
    foreach ($c in [char[]]([char]'R'..[char]'Z')) {
        if ($used -notcontains $c) { return $c }
    }
    return $null
}

function Resolve-OsuUpdateFolderFromZip {
    param([string]$Path,[System.Windows.Forms.TextBox]$LogBox)

    if ([string]::IsNullOrWhiteSpace($Path)) { throw "OSU1 path is empty." }
    if (!(Test-Path -LiteralPath $Path)) { throw "OSU1 path not found: $Path" }

    $item = Get-Item -LiteralPath $Path
    if ($item.Extension -ine ".zip") {
        throw "Only OSU1.zip is supported in this tool."
    }

    $extractRoot = Join-Path $env:TEMP ("osu1_extract_" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $extractRoot | Out-Null
    Write-Log $LogBox "Extracting OSU1 zip: $($item.FullName)"
    Expand-Archive -LiteralPath $item.FullName -DestinationPath $extractRoot -Force

    $candidate = Get-ChildItem -LiteralPath $extractRoot -Recurse -Directory |
        Where-Object { $_.Name -in @('$SystemUpdate', 'SystemUpdate') } |
        Select-Object -First 1
    if ($candidate) { return $candidate.FullName }

    throw "No '$SystemUpdate' folder found in zip."
}

function Download-Osu1Zip {
    param(
        [string]$Url,
        [string]$DestinationZip,
        [System.Windows.Forms.TextBox]$LogBox
    )
    if ([string]::IsNullOrWhiteSpace($DestinationZip)) {
        throw "Destination path is empty."
    }
    Write-Log $LogBox "Downloading OSU1 from: $Url"
    Invoke-WebRequest -Uri $Url -OutFile $DestinationZip -UseBasicParsing
    if (!(Test-Path -LiteralPath $DestinationZip)) {
        throw "Downloaded file not found: $DestinationZip"
    }
    $size = (Get-Item -LiteralPath $DestinationZip).Length
    Write-Log $LogBox "Download finished: $DestinationZip ($size bytes)"
}

function Get-SystemUpdatePartition {
    param([int]$DiskNumber)
    $p = Get-Partition -DiskNumber $DiskNumber -ErrorAction Stop |
        Where-Object { $_.Guid -eq [guid]$PART_GUID_4 } |
        Select-Object -First 1
    if ($p) { return $p }

    return Get-Partition -DiskNumber $DiskNumber -PartitionNumber 4 -ErrorAction SilentlyContinue
}

function Ensure-SystemUpdateLetter {
    param([int]$DiskNumber,[System.Windows.Forms.TextBox]$LogBox)
    $part = Get-SystemUpdatePartition -DiskNumber $DiskNumber
    if (-not $part) { throw "System Update partition not found on selected disk." }

    $letter = $part.DriveLetter
    if (-not $letter) {
        $free = Get-FreeDriveLetter
        if (-not $free) { throw "No free drive letter available (R-Z)." }
        Set-Partition -DiskNumber $DiskNumber -PartitionNumber $part.PartitionNumber -NewDriveLetter $free
        $letter = $free
        Write-Log $LogBox "Assigned temporary drive letter: $letter"
    }
    return $letter
}

function Copy-Osu1ToDiskSystemUpdate {
    param([int]$DiskNumber,[string]$OsuPath,[System.Windows.Forms.TextBox]$LogBox)

    $srcUpdate = Resolve-OsuUpdateFolderFromZip -Path $OsuPath -LogBox $LogBox
    Write-Log $LogBox "OSU source resolved: $srcUpdate"

    $letter = Ensure-SystemUpdateLetter -DiskNumber $DiskNumber -LogBox $LogBox
    $dstRoot = "$letter`:\"
    $dstA = Join-Path $dstRoot "A"
    $dstB = Join-Path $dstRoot "B"
    New-Item -ItemType Directory -Path $dstA -Force | Out-Null
    New-Item -ItemType Directory -Path $dstB -Force | Out-Null

    $abFiles = @("host.xvd","SettingsTemplate.xvd","system.xvd","systemaux.xvd","systemmisc.xvd","systemtools.xvd")
    $rootFiles = @("updater.xvd")

    $missing = @()
    foreach ($f in ($abFiles + $rootFiles)) {
        $src = Join-Path $srcUpdate $f
        if (!(Test-Path -LiteralPath $src)) { $missing += $f }
    }
    if ($missing.Count -gt 0) { throw "OSU1 is missing required files: $([string]::Join(', ', $missing))" }

    Write-Log $LogBox "Copying OSU1 files (README layout: A/, B/, updater.xvd)..."
    foreach ($f in $abFiles) {
        $src = Join-Path $srcUpdate $f
        Copy-Item -LiteralPath $src -Destination (Join-Path $dstA $f) -Force
        Copy-Item -LiteralPath $src -Destination (Join-Path $dstB $f) -Force
    }
    Copy-Item -LiteralPath (Join-Path $srcUpdate "updater.xvd") -Destination (Join-Path $dstRoot "updater.xvd") -Force
    Write-Log $LogBox "OSU1 copy finished."
}

function Repair-BootAnimation {
    param([int]$DiskNumber,[string]$BootAnimFile,[string]$ProfileName,[System.Windows.Forms.TextBox]$LogBox)

    if ([string]::IsNullOrWhiteSpace($BootAnimFile)) { throw "Bootanimation path is empty." }
    if (!(Test-Path -LiteralPath $BootAnimFile)) { throw "Bootanimation file not found: $BootAnimFile" }

    $letter = Ensure-SystemUpdateLetter -DiskNumber $DiskNumber -LogBox $LogBox
    $root = "$letter`:\"
    $a = Join-Path $root "A"
    $b = Join-Path $root "B"
    New-Item -ItemType Directory -Path $a -Force | Out-Null
    New-Item -ItemType Directory -Path $b -Force | Out-Null

    Write-Log $LogBox "Repair bootanimation ($ProfileName) -> A\\bootanim.dat + B\\bootanim.dat"
    Copy-Item -LiteralPath $BootAnimFile -Destination (Join-Path $a "bootanim.dat") -Force
    Copy-Item -LiteralPath $BootAnimFile -Destination (Join-Path $b "bootanim.dat") -Force
    Write-Log $LogBox "Bootanimation repair finished."
}

function Prepare-XboxDisk {
    param([int]$DiskNumber,[int64]$UserSizeBytes,[string]$DiskGuid,[string]$GdiskPath,[System.Windows.Forms.TextBox]$LogBox)

    $d = Get-Disk -Number $DiskNumber
    if ($d.IsSystem -or $d.IsBoot) { throw "Selected disk is system/boot disk." }

    Write-Log $LogBox "Target disk: $DiskNumber ($($d.FriendlyName), $([math]::Round($d.Size/1GB,2)) GiB)"
    Write-Log $LogBox "User Content size: $UserSizeBytes bytes"

    Write-Log $LogBox "Clearing disk..."
    Set-Disk -Number $DiskNumber -IsOffline $false
    Set-Disk -Number $DiskNumber -IsReadOnly $false
    Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false
    Initialize-Disk -Number $DiskNumber -PartitionStyle GPT -Confirm:$false

    $reserved = Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue | Where-Object { $_.Type -eq "Reserved" }
    if ($reserved) { $reserved | Remove-Partition -Confirm:$false -ErrorAction SilentlyContinue }

    Write-Log $LogBox "Creating partitions..."
    $p1 = New-Partition -DiskNumber $DiskNumber -Size $TEMP_SIZE
    $p2 = New-Partition -DiskNumber $DiskNumber -Size $UserSizeBytes
    $p3 = New-Partition -DiskNumber $DiskNumber -Size $SUPPORT_SIZE
    $p4 = New-Partition -DiskNumber $DiskNumber -Size $UPDATE_SIZE
    $p5 = New-Partition -DiskNumber $DiskNumber -Size $UPDATE2_SIZE

    Write-Log $LogBox "Formatting NTFS volumes..."
    Format-Volume -Partition $p1 -FileSystem NTFS -NewFileSystemLabel "Temp Content" -Confirm:$false | Out-Null
    Format-Volume -Partition $p2 -FileSystem NTFS -NewFileSystemLabel "User Content" -Confirm:$false | Out-Null
    Format-Volume -Partition $p3 -FileSystem NTFS -NewFileSystemLabel "System Support" -Confirm:$false | Out-Null
    Format-Volume -Partition $p4 -FileSystem NTFS -NewFileSystemLabel "System Update" -Confirm:$false | Out-Null
    Format-Volume -Partition $p5 -FileSystem NTFS -NewFileSystemLabel "System Update 2" -Confirm:$false | Out-Null

    Write-Log $LogBox "Applying Xbox disk+partition GUID values..."
    Set-XboxGuids -diskNum $DiskNumber -diskGuid $DiskGuid -gdiskPath $GdiskPath

    $parts = Get-Partition -DiskNumber $DiskNumber | Sort-Object PartitionNumber
    Write-Log $LogBox "Done. Partition count: $($parts.Count)"
}

function Invoke-Layout {
    param(
        [string]$Mode,
        [System.Windows.Forms.ComboBox]$DiskCombo,
        [System.Windows.Forms.TextBox]$LogBox,
        [System.Windows.Forms.TextBox]$OsuPathBox,
        [System.Windows.Forms.CheckBox]$CopyOsuAfterCreate
    )

    if ($DiskCombo.SelectedItem -eq $null) {
        [System.Windows.Forms.MessageBox]::Show("Select target disk first.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }

    $disk = $DiskCombo.SelectedItem.Tag
    $fixed = $TEMP_SIZE + $SUPPORT_SIZE + $UPDATE_SIZE + $UPDATE2_SIZE

    switch ($Mode) {
        "500" { $user = 391915765760L;  $diskGuid = $DISK_GUID_500 }
        "1TB" { $user = 838592364544L;  $diskGuid = $DISK_GUID_1TB }
        "2TB" { $user = 1784558911488L; $diskGuid = $DISK_GUID_2TB }
        "CUSTOM" {
            if ($disk.Size -lt ($fixed + $MIN_CUSTOM_USER_SIZE)) {
                [System.Windows.Forms.MessageBox]::Show("Disk too small for custom mode: need fixed partitions + 50GB User Content minimum.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                return
            }
            $user = [math]::Floor(($disk.Size - $fixed) / 1GB) * 1GB
            if ($user -lt $MIN_CUSTOM_USER_SIZE) {
                [System.Windows.Forms.MessageBox]::Show("Computed User Content is below 50GB minimum.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                return
            }
            $diskGuid = $DISK_GUID_500
        }
        default { return }
    }

    if ($disk.Size -lt ($fixed + $user)) {
        [System.Windows.Forms.MessageBox]::Show("Selected disk is too small for $Mode layout.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        return
    }

    $confirm = [System.Windows.Forms.MessageBox]::Show(
        "This will ERASE ALL DATA on disk $($disk.Number) ($($disk.FriendlyName)).`r`n`r`nContinue?",
        "Confirm destructive action",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning
    )
    if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    try {
        $gdiskPath = Resolve-GdiskPath -LogBox $LogBox
        Prepare-XboxDisk -DiskNumber $disk.Number -UserSizeBytes $user -DiskGuid $diskGuid -GdiskPath $gdiskPath -LogBox $LogBox
        if ($CopyOsuAfterCreate.Checked -and -not [string]::IsNullOrWhiteSpace($OsuPathBox.Text)) {
            Copy-Osu1ToDiskSystemUpdate -DiskNumber $disk.Number -OsuPath $OsuPathBox.Text -LogBox $LogBox
        }
        [System.Windows.Forms.MessageBox]::Show("Disk prepared successfully.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    } catch {
        Write-Log $LogBox ("ERROR: " + $_.Exception.Message)
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message,"Error",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    }
}

$form = New-Object System.Windows.Forms.Form
$form.Text = "Xbox One HDD Tool"
$form.ClientSize = New-Object System.Drawing.Size(840, 500)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedSingle
$form.MaximizeBox = $false
$form.MinimizeBox = $true

$lblInfo = New-Object System.Windows.Forms.Label
$lblInfo.Text = "Create: 500GB / 1TB / 2TB / Custom (min fixed + 50GB user). OSU1 copy uses A/B/updater layout. Run as Administrator."
$lblInfo.AutoSize = $true
$lblInfo.Location = New-Object System.Drawing.Point(12, 12)
$form.Controls.Add($lblInfo)

$lblDisk = New-Object System.Windows.Forms.Label
$lblDisk.Text = "Target Disk:"
$lblDisk.AutoSize = $true
$lblDisk.Location = New-Object System.Drawing.Point(12, 45)
$form.Controls.Add($lblDisk)

$cbDisk = New-Object System.Windows.Forms.ComboBox
$cbDisk.DropDownStyle = "DropDownList"
$cbDisk.Location = New-Object System.Drawing.Point(12, 65)
$cbDisk.Size = New-Object System.Drawing.Size(650, 24)
$form.Controls.Add($cbDisk)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = "Refresh Disks"
$btnRefresh.Location = New-Object System.Drawing.Point(670, 63)
$btnRefresh.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btnRefresh)

$lblOsu = New-Object System.Windows.Forms.Label
$lblOsu.Text = "OSU1.zip path:"
$lblOsu.AutoSize = $true
$lblOsu.Location = New-Object System.Drawing.Point(12, 101)
$form.Controls.Add($lblOsu)

$tbOsu = New-Object System.Windows.Forms.TextBox
$tbOsu.Location = New-Object System.Drawing.Point(12, 121)
$tbOsu.Size = New-Object System.Drawing.Size(650, 24)
$form.Controls.Add($tbOsu)

$btnBrowseOsu = New-Object System.Windows.Forms.Button
$btnBrowseOsu.Text = "Browse OSU1"
$btnBrowseOsu.Location = New-Object System.Drawing.Point(670, 119)
$btnBrowseOsu.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btnBrowseOsu)

$btnDownloadOsu = New-Object System.Windows.Forms.Button
$btnDownloadOsu.Text = "Download OSU1"
$btnDownloadOsu.Location = New-Object System.Drawing.Point(670, 151)
$btnDownloadOsu.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btnDownloadOsu)

$lblBootOgs = New-Object System.Windows.Forms.Label
$lblBootOgs.Text = "Bootanim OG/S path:"
$lblBootOgs.AutoSize = $true
$lblBootOgs.Location = New-Object System.Drawing.Point(12, 189)
$form.Controls.Add($lblBootOgs)

$tbBootOgs = New-Object System.Windows.Forms.TextBox
$tbBootOgs.Location = New-Object System.Drawing.Point(12, 209)
$tbBootOgs.Size = New-Object System.Drawing.Size(650, 24)
$tbBootOgs.Text = $DEFAULT_BOOTANIM_OGS
$form.Controls.Add($tbBootOgs)

$btnBrowseBootOgs = New-Object System.Windows.Forms.Button
$btnBrowseBootOgs.Text = "Browse OG/S"
$btnBrowseBootOgs.Location = New-Object System.Drawing.Point(670, 207)
$btnBrowseBootOgs.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btnBrowseBootOgs)

$lblBootX = New-Object System.Windows.Forms.Label
$lblBootX.Text = "Bootanim X path:"
$lblBootX.AutoSize = $true
$lblBootX.Location = New-Object System.Drawing.Point(12, 239)
$form.Controls.Add($lblBootX)

$tbBootX = New-Object System.Windows.Forms.TextBox
$tbBootX.Location = New-Object System.Drawing.Point(12, 259)
$tbBootX.Size = New-Object System.Drawing.Size(650, 24)
$tbBootX.Text = $DEFAULT_BOOTANIM_X
$form.Controls.Add($tbBootX)

$btnBrowseBootX = New-Object System.Windows.Forms.Button
$btnBrowseBootX.Text = "Browse X"
$btnBrowseBootX.Location = New-Object System.Drawing.Point(670, 257)
$btnBrowseBootX.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btnBrowseBootX)

$chkCopyOsu = New-Object System.Windows.Forms.CheckBox
$chkCopyOsu.Text = "Copy OSU1 after create"
$chkCopyOsu.AutoSize = $true
$chkCopyOsu.Checked = $true
$chkCopyOsu.Location = New-Object System.Drawing.Point(12, 293)
$form.Controls.Add($chkCopyOsu)

$btnCopyOnly = New-Object System.Windows.Forms.Button
$btnCopyOnly.Text = "Copy OSU1 Only"
$btnCopyOnly.Location = New-Object System.Drawing.Point(670, 289)
$btnCopyOnly.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btnCopyOnly)

$btnBootX = New-Object System.Windows.Forms.Button
$btnBootX.Text = "Repair Bootanim X"
$btnBootX.Location = New-Object System.Drawing.Point(336, 289)
$btnBootX.Size = New-Object System.Drawing.Size(160, 24)
$form.Controls.Add($btnBootX)

$btnBootOgS = New-Object System.Windows.Forms.Button
$btnBootOgS.Text = "Repair Bootanim OG/S"
$btnBootOgS.Location = New-Object System.Drawing.Point(500, 289)
$btnBootOgS.Size = New-Object System.Drawing.Size(170, 24)
$form.Controls.Add($btnBootOgS)

$btn500 = New-Object System.Windows.Forms.Button
$btn500.Text = "Create 500GB"
$btn500.Location = New-Object System.Drawing.Point(12, 327)
$btn500.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btn500)

$btn1TB = New-Object System.Windows.Forms.Button
$btn1TB.Text = "Create 1TB"
$btn1TB.Location = New-Object System.Drawing.Point(174, 327)
$btn1TB.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btn1TB)

$btn2TB = New-Object System.Windows.Forms.Button
$btn2TB.Text = "Create 2TB"
$btn2TB.Location = New-Object System.Drawing.Point(336, 327)
$btn2TB.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btn2TB)

$btnCustom = New-Object System.Windows.Forms.Button
$btnCustom.Text = "Create Custom"
$btnCustom.Location = New-Object System.Drawing.Point(498, 327)
$btnCustom.Size = New-Object System.Drawing.Size(150, 24)
$form.Controls.Add($btnCustom)

$tbLog = New-Object System.Windows.Forms.TextBox
$tbLog.Multiline = $true
$tbLog.ScrollBars = "Vertical"
$tbLog.ReadOnly = $true
$tbLog.Location = New-Object System.Drawing.Point(12, 377)
$tbLog.Size = New-Object System.Drawing.Size(816, 90)
$tbLog.Font = New-Object System.Drawing.Font("Consolas", 10)
$form.Controls.Add($tbLog)

function Refresh-DiskList {
    $cbDisk.Items.Clear()
    $disks = Get-TargetDisks
    foreach ($d in $disks) {
        $sizeGiB = [math]::Round($d.Size / 1GB, 2)
        $entry = New-Object PSObject -Property @{
            Text = "Disk $($d.Number) | $($d.FriendlyName) | $sizeGiB GiB | $($d.BusType)"
            Tag  = $d
        }
        [void]$cbDisk.Items.Add($entry)
    }
    $cbDisk.DisplayMember = "Text"
    if ($cbDisk.Items.Count -gt 0) { $cbDisk.SelectedIndex = 0 }
    Write-Log $tbLog "Disk list refreshed. Found: $($cbDisk.Items.Count)"
}

$btnRefresh.Add_Click({ Refresh-DiskList })
$btnBrowseOsu.Add_Click({
    $open = New-Object System.Windows.Forms.OpenFileDialog
    $open.Filter = "OSU1 zip (*.zip)|*.zip"
    $open.Title = "Select OSU1.zip"
    if ($open.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $tbOsu.Text = $open.FileName }
})
$btnDownloadOsu.Add_Click({
    try {
        $save = New-Object System.Windows.Forms.SaveFileDialog
        $save.Filter = "OSU1 zip (*.zip)|*.zip"
        $save.FileName = "OSU1.zip"
        $save.Title = "Save downloaded OSU1.zip"
        if ($save.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
        Download-Osu1Zip -Url $OSU1_URL -DestinationZip $save.FileName -LogBox $tbLog
        $tbOsu.Text = $save.FileName
        [System.Windows.Forms.MessageBox]::Show("OSU1 downloaded successfully.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    } catch {
        Write-Log $tbLog ("ERROR: " + $_.Exception.Message)
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message,"Download error",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    }
})
$btnBrowseBootOgs.Add_Click({
    $open = New-Object System.Windows.Forms.OpenFileDialog
    $open.Filter = "bootanim.dat|bootanim.dat|All files (*.*)|*.*"
    $open.Title = "Select bootanim.dat for OG/S"
    if ($open.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $tbBootOgs.Text = $open.FileName }
})
$btnBrowseBootX.Add_Click({
    $open = New-Object System.Windows.Forms.OpenFileDialog
    $open.Filter = "bootanim.dat|bootanim.dat|All files (*.*)|*.*"
    $open.Title = "Select bootanim.dat for X"
    if ($open.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $tbBootX.Text = $open.FileName }
})

$btnCopyOnly.Add_Click({
    if ($cbDisk.SelectedItem -eq $null) {
        [System.Windows.Forms.MessageBox]::Show("Select target disk first.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    if ([string]::IsNullOrWhiteSpace($tbOsu.Text)) {
        [System.Windows.Forms.MessageBox]::Show("Set OSU1 path first.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    $disk = $cbDisk.SelectedItem.Tag
    try {
        Copy-Osu1ToDiskSystemUpdate -DiskNumber $disk.Number -OsuPath $tbOsu.Text -LogBox $tbLog
        [System.Windows.Forms.MessageBox]::Show("OSU1 copied successfully.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    } catch {
        Write-Log $tbLog ("ERROR: " + $_.Exception.Message)
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message,"Error",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    }
})

$btnBootOgS.Add_Click({
    if ($cbDisk.SelectedItem -eq $null) {
        [System.Windows.Forms.MessageBox]::Show("Select target disk first.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    $disk = $cbDisk.SelectedItem.Tag
    try {
        Repair-BootAnimation -DiskNumber $disk.Number -BootAnimFile $tbBootOgs.Text -ProfileName "OG/S" -LogBox $tbLog
        [System.Windows.Forms.MessageBox]::Show("Bootanimation OG/S copied to A/B.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    } catch {
        Write-Log $tbLog ("ERROR: " + $_.Exception.Message)
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message,"Error",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    }
})

$btnBootX.Add_Click({
    if ($cbDisk.SelectedItem -eq $null) {
        [System.Windows.Forms.MessageBox]::Show("Select target disk first.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    $disk = $cbDisk.SelectedItem.Tag
    try {
        Repair-BootAnimation -DiskNumber $disk.Number -BootAnimFile $tbBootX.Text -ProfileName "X" -LogBox $tbLog
        [System.Windows.Forms.MessageBox]::Show("Bootanimation X copied to A/B.","Xbox One HDD Tool",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
    } catch {
        Write-Log $tbLog ("ERROR: " + $_.Exception.Message)
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message,"Error",[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    }
})

$btn500.Add_Click({ Invoke-Layout -Mode "500" -DiskCombo $cbDisk -LogBox $tbLog -OsuPathBox $tbOsu -CopyOsuAfterCreate $chkCopyOsu })
$btn1TB.Add_Click({ Invoke-Layout -Mode "1TB" -DiskCombo $cbDisk -LogBox $tbLog -OsuPathBox $tbOsu -CopyOsuAfterCreate $chkCopyOsu })
$btn2TB.Add_Click({ Invoke-Layout -Mode "2TB" -DiskCombo $cbDisk -LogBox $tbLog -OsuPathBox $tbOsu -CopyOsuAfterCreate $chkCopyOsu })
$btnCustom.Add_Click({ Invoke-Layout -Mode "CUSTOM" -DiskCombo $cbDisk -LogBox $tbLog -OsuPathBox $tbOsu -CopyOsuAfterCreate $chkCopyOsu })

if (-not (Test-IsAdmin)) {
    [System.Windows.Forms.MessageBox]::Show(
        "Run this script as Administrator.",
        "Xbox One HDD Tool",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Warning
    ) | Out-Null
}

Refresh-DiskList
[void]$form.ShowDialog()
