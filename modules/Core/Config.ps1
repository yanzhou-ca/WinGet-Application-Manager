<#
.SYNOPSIS
    Returns the default application settings.

.DESCRIPTION
    Provides the default configuration including category keyword mappings used for
    classifying applications into categories such as Browser, Development, Media, etc.
#>
function Get-DefaultSettings {
[CmdletBinding()]
[OutputType([System.Collections.Hashtable])]
param()

return @{
    CategoryMappings = @{
        'Browser'       = @(
            'chrome', 'firefox', 'edge', 'brave', 'opera', 'vivaldi', 'browser', 'chromium',
            'waterfox', 'tor browser', 'safari', 'webview', 'arc', 'librewolf', 'floorp',
            'zen browser', 'pale moon', 'basilisk', 'qutebrowser', 'min browser', 'lynx',
            'midori', 'falkon', 'otter browser', 'ephemeral', 'ungoogled', 'iridium',
            'thorium', 'mullvad browser', 'ladybird', 'ladybird browser'
        )
        'Development'   = @(
            'visual studio', 'vscode', 'code', 'git', 'python', 'docker', 'postman', 'powershell',
            'sdk', 'jdk', 'dotnet', 'nodejs', 'jetbrains', 'intellij', 'eclipse', 'netbeans',
            'sublime', 'atom', 'notepad++', 'compiler', 'gcc', 'mingw', 'cmake', 'maven',
            'gradle', 'npm', 'yarn', 'ruby', 'rust', 'golang', 'php', 'perl', 'swift',
            'kotlin', 'scala', 'terminal', 'console',
            'cursor', 'windsurf', 'zed', 'helix', 'neovim', 'vim', 'emacs', 'nano',
            'git extensions', 'gitkraken', 'sourcetree', 'github desktop', 'fork', 'tortoisegit',
            'winmerge', 'beyond compare', 'araxis', 'p4merge', 'meld',
            'terraform', 'ansible', 'vagrant', 'kubectl', 'helm', 'kubernetes',
            'virtualbox', 'vmware', 'hyper-v', 'wsl', 'multipass',
            'android studio', 'flutter', 'dart', 'typescript', 'deno', 'bun',
            'redis', 'mongodb', 'postgresql', 'mysql', 'sqlite', 'mariadb', 'cassandra',
            'elasticsearch', 'kibana', 'grafana', 'prometheus', 'datadog',
            'nginx', 'apache', 'caddy', 'iis', 'wamp', 'xampp', 'laragon',
            'insomnia', 'httpie', 'bruno', 'hoppscotch', 'paw', 'rapidapi', 'swagger',
            'lua', 'haskell', 'erlang', 'elixir', 'clojure', 'julia', 'nim', 'zig',
            'nvm', 'pyenv', 'rbenv', 'asdf', 'mise', 'sdkman',
            'visual code', 'rider', 'clion', 'goland', 'pycharm', 'webstorm', 'rubymine',
            'datagrip', 'aqua', 'fleet', 'rustrover', 'appcode', 'android sdk',
            'notepadplusplus', 'emacs gnu', 'micro editor', 'kakoune', 'lite xl',
            'msbuild', 'nuget', 'dotnet sdk', 'dotnet runtime', 'aspnet',
            'windows terminal', 'conemu', 'cmder', 'hyper terminal', 'warp', 'alacritty',
            'kitty terminal', 'mintty', 'babun', 'cygwin', 'msys2', 'git bash'
        )
        'Media'         = @(
            'vlc', 'spotify', 'audacity', 'handbrake', 'plex', 'kodi', 'itunes', 'music',
            'video', 'obs', 'media player', 'winamp', 'foobar', 'aimp', 'potplayer',
            'kmplayer', 'gom player', 'dolby', 'audio', 'atmos', 'dts', 'sound', 'codec',
            'ffmpeg', 'premiere', 'after effects', 'davinci', 'resolve', 'filmora',
            'camtasia', 'bandicam',
            'mpv', 'mpc-hc', 'mpc-be', 'media player classic',
            'stremio', 'jellyfin', 'emby', 'infuse', 'plex media', 'plex player',
            'clementine', 'musicbee', 'strawberry', 'quodlibet', 'mediamonkey', 'vox',
            'deadbeef', 'rhythmbox', 'amarok', 'cmus', 'ncmpcpp',
            'reaper', 'ableton', 'lmms', 'ardour', 'mixxx', 'garageband', 'fl studio',
            'studio one', 'bitwig', 'cakewalk', 'pro tools', 'logic',
            'voicemeeter', 'equalizer apo', 'peace', 'soundswitch', 'eartrumpet',
            'losslesscut', 'shotcut', 'kdenlive', 'openshot', 'cinelerra', 'pitivi',
            'vegas pro', 'magix', 'videopad', 'movavi', 'clipchamp', 'capcut', 'descript',
            'fraps record', 'bandicam record', 'shadowplay', 'relive', 'action', 'gecata',
            'virtualhere', 'daemon tools', 'imgburn', 'burnerxp', 'ashampoo burning',
            'tidal', 'deezer', 'amazon music', 'youtube music', 'soundcloud',
            'vlc player', 'plex pass', 'channels dvr', 'nextpvr', 'mediaportal'
        )
        'Utilities'     = @(
            '7-zip', '7zip', 'winrar', 'winzip', 'powertoys', 'everything', 'cpu-z', 'hwinfo',
            'rufus', 'putty', 'teracopy', 'greenshot', 'sharex', 'ccleaner', 'recuva',
            'defraggler', 'speccy', 'autoruns', 'process explorer', 'wireshark', 'fiddler',
            'soapui', 'crystal', 'diskinfo', 'treesize', 'windirstat', 'spacesniffer',
            'bleachbit', 'revo', 'iobit', 'glary', 'thunderbolt', 'control center',
            'command center', 'graphics command',
            'crystaldiskinfo', 'crystaldiskmark', 'hdtune', 'hd sentinel',
            'gpu-z', 'hwmonitor', 'open hardware monitor', 'openhardwaremon',
            'aida64', 'cinebench', 'pcmark', 'geekbench', 'furmark', 'prime95', 'memtest',
            'hasher', 'hashcheck', 'winmd5', 'fciv', 'rapidcrc',
            'winscp', 'filezilla', 'cyberduck', 'transmit', 'commander one',
            'total commander', 'double commander', 'freecommander', 'directory opus',
            'q-dir', 'one commander', 'files app', 'xplorer2',
            'bulk rename', 'advanced renamer', 'ant renamer',
            'autohotkey', 'ahk', 'keypirinha', 'launchy', 'listary', 'wox', 'ueli',
            'fluent search', 'flow launcher', 'albert', 'raycast',
            'ditto', 'clipboard master', 'pasta', 'clcl', 'arsclip',
            'notepad', 'notepad2', 'notepad3', 'metapad',
            'treesizefree', 'scanner', 'sequoiaview', 'altap salamander',
            'resharper', 'process hacker', 'system informer', 'procmon',
            'sysinternals', 'portmon', 'regmon', 'tcpview', 'pstools',
            'ninite', 'chocolatey', 'scoop', 'winget', 'npackd',
            'sandboxie', 'shade sandbox', 'windows sandbox',
            'rclone', 'robocopy', 'fastcopy', 'asynccopy', 'ultracopier',
            'teamviewer', 'anydesk', 'ultraviewer', 'rustdesk', 'parsec', 'moonlight',
            'vnc', 'tightvnc', 'realvnc', 'tigervnc', 'uvnc',
            'mobaxterm', 'kitty ssh', 'bitvise', 'securecrt', 'solar-putty'
        )
        'Gaming'        = @(
            'steam', 'epic', 'gog', 'origin', 'uplay', 'ubisoft', 'battle.net', 'overwolf',
            'playnite', 'curseforge', 'twitch', 'nvidia', 'geforce', 'radeon', 'amd software',
            'razer', 'logitech', 'corsair', 'msi afterburner', 'rivatuner', 'fraps',
            'gaming', 'game',
            'ea app', 'ea desktop', 'rockstar launcher', 'rockstar games',
            'bethesda launcher', 'xbox', 'game pass', 'xbox app', 'gamepass', 'gamepass app',
            'heroic games', 'heroic launcher', 'lutris', 'bottles',
            'retroarch', 'dolphin', 'pcsx2', 'rpcs3', 'cemu', 'yuzu', 'ryujinx',
            'citra', 'ppsspp', 'duckstation', 'xemu', 'flycast', 'mame', 'dosbox',
            'scummvm', 'demul', 'epsxe', 'project64', 'mupen64plus', 'melonds',
            'launchbox', 'bigbox', 'emulation station', 'pegasus',
            'bluestacks', 'nox player', 'gameloop', 'memu', 'ldplayer',
            'ds4windows', 'dualsensex', 'rewasd', 'xpadder', 'input mapper',
            'joystick gremlin', 'vjoy', 'x360ce', 'antimicro', 'controllermate',
            'msi dragon center', 'msi center', 'armory crate', 'asus armory',
            'synapse', 'icue', 'ghub', 'lghub', 'steelseries gg',
            'hyperx ngenuity', 'roccat swarm', 'roccat neon',
            'fps monitor', 'afterburner overlay', 'rtss', 'riva tuner',
            'voicemod', 'krisp', 'nvidia rtx voice', 'synaptics',
            'medal', 'insights', 'tracker network', 'overwolf plugins'
        )
        'Communication' = @(
            'discord', 'slack', 'teams', 'zoom', 'skype', 'telegram', 'whatsapp', 'signal',
            'messenger', 'viber', 'line', 'wechat', 'element', 'matrix', 'mumble',
            'teamspeak', 'ventrilo', 'jitsi', 'webex', 'gotomeeting',
            'mattermost', 'rocketchat', 'revolt', 'guilded', 'zulip',
            'workplace', 'chime', 'ringcentral', 'google meet', 'google chat',
            'wire', 'keybase', 'wickr', 'briar', 'jami', 'linphone',
            'pidgin', 'kopete', 'beeper', 'texts', 'schildichat',
            'thunderbird', 'mail', 'mailspring', 'postbox', 'bluemail',
            'spike email', 'airmail', 'missive', 'mimestream', 'em client',
            'outlook new', 'outlook classic', 'windows mail',
            'blink', 'loom', 'claap', 'grain', 'fathom', 'otter ai', 'krisp',
            'microsoft teams', 'microsoft lync', 'cisco jabber', 'cisco webex',
            'google voice', 'vonage', 'ringcentral meetings',
            'slack desktop', 'discord ptb', 'discord canary',
            'guilded desktop', 'telegram desktop', 'whatsapp desktop',
            'signal desktop', 'viber desktop', 'line desktop'
        )
        'Productivity'  = @(
            'office', 'word', 'excel', 'powerpoint', 'outlook', 'onenote', 'access',
            'libreoffice', 'openoffice', 'onlyoffice', 'todoist', 'trello', 'notion',
            'obsidian', 'roam', 'evernote', 'joplin', 'simplenote', 'acrobat', 'reader',
            'pdf', 'foxit', 'sumatra', 'calibre', 'kindle',
            'microsoft 365', 'office 365', 'microsoft office',
            'logseq', 'remnote', 'craft', 'bear', 'notesnook', 'standard notes',
            'capacities', 'reflect', 'amplenote', 'affine', 'appflowy',
            'taskade', 'asana', 'monday', 'linear', 'height', 'plane', 'clickup',
            'jira', 'confluence', 'basecamp', 'teamwork', 'wrike', 'smartsheet',
            'xmind', 'mindmanager', 'freemind', 'freeplane', 'mindnode',
            'draw.io', 'drawio', 'miro', 'mural', 'lucidchart', 'whimsical',
            'typora', 'ghostwriter', 'marktext', 'zettlr', 'haroopad', 'markdownpad',
            'scrivener', 'ulysses', 'manuskript', 'focuswriter', 'writeroom',
            'grammarly', 'languagetool', 'deepl', 'reverso', 'deepai',
            'zotero', 'mendeley', 'endnote', 'jabref', 'citavi',
            'anki', 'memrise', 'duolingo', 'rosetta stone',
            'readwise', 'instapaper', 'pocket', 'raindrop',
            'adobe acrobat', 'pdf xchange', 'nitro pdf', 'pdfshaper', 'pdfreader',
            'pdf24', 'pdfsam', 'ilovepdf', 'smallpdf',
            'treesheets', 'vym', 'compendium', 'semantik',
            'ticktick', 'things', 'omnifocus', '2do', 'taskwarrior'
        )
        'Security'      = @(
            'malwarebytes', 'bitdefender', 'kaspersky', 'norton', 'mcafee', 'avast', 'avg',
            'avira', 'eset', 'sophos', 'trend micro', 'windows defender', 'bitwarden',
            '1password', 'lastpass', 'keepass', 'dashlane', 'roboform', 'veracrypt',
            'truecrypt', 'bitlocker', 'firewall', 'vpn', 'nordvpn', 'expressvpn',
            'protonvpn', 'wireguard', 'openvpn',
            'crowdstrike', 'sentinelone', 'cylance', 'carbon black', 'trellix',
            'f-secure', 'fsecure', 'g data', 'panda', 'comodo', 'emsisoft',
            'hitmanpro', 'malwarebytes adwcleaner', 'spybot', 'superantispyware',
            'clamav', 'clamwin', 'clam sentinel',
            'enpass', 'sticky password', 'safeincloud', 'keeper', 'passwork',
            'wazuh', 'ossec', 'zeek', 'snort', 'suricata',
            'burp suite', 'nmap', 'zenmap', 'wireshark network', 'nessus',
            'metasploit', 'hashcat', 'john the ripper', 'aircrack',
            'veracrypt portable', 'cryptomator', 'boxcryptor', 'axcrypt',
            'authy', '2fas', 'microsoft authenticator', 'google authenticator',
            'yubico', 'yubikey', 'totp', '2fa authenticator',
            'privacybadger', 'ublock origin', 'adguard', 'nextdns', 'pihole',
            'mullvad', 'tailscale', 'zerotier', 'netbird', 'headscale',
            'sandboxie plus', 'cuckoo', 'any.run', 'flare-vm',
            'windows security', 'defender for endpoint', 'security center'
        )
        'Graphics'      = @(
            'photoshop', 'illustrator', 'gimp', 'inkscape', 'blender', 'krita', 'paint.net',
            'paint', 'figma', 'sketch', 'affinity', 'coreldraw', 'lightroom', 'capture one',
            'darktable', 'rawtherapee', '3ds max', 'maya', 'cinema 4d', 'houdini', 'zbrush',
            'substance',
            'affinity photo', 'affinity designer', 'affinity publisher', 'serif affinity',
            'adobe xd', 'adobe fresco', 'adobe firefly', 'adobe dimension',
            'penpot', 'lunacy', 'framer', 'plasmic', 'protopie',
            'aseprite', 'libresprite', 'pixelorama', 'pixaki', 'pyxel edit',
            'clip studio', 'clip studio paint', 'medibang', 'firealpaca', 'fire alpaca',
            'sketchbook', 'autodesk sketchbook', 'paintstorm', 'artweaver', 'mypaint',
            'corel painter', 'rebelle', 'procreate',
            'nomadsculpt', 'plasticity', 'modo', 'cinema4d', 'rhino', 'rhino3d',
            'solidworks', 'autocad', 'autodesk', 'fusion 360', 'inventor',
            'freecad', 'openscad', 'meshmixer', 'meshlab', 'cura', 'prusaslicer',
            'tinkercad', 'onshape', 'shapr3d',
            'natron', 'nuke studio', 'katana', 'mocha',
            'topaz', 'luminar', 'on1', 'skylum', 'dxo photolab', 'exposure',
            'canva', 'adobe express', 'piktochart', 'visme', 'crello', 'desygner',
            'color picker', 'gpick', 'just color picker', 'colorpicker',
            'snagit', 'faststone capture', 'picpick', 'lightshot', 'flameshot',
            'irfanview', 'xnview', 'faststone image viewer', 'jpegview', 'nomacs'
        )
        'System'        = @(
            'runtime', 'redistributable', 'vcredist', 'framework', 'native', 'vclibs',
            'webview', 'windows sdk', 'windows kit', '.net', 'visual c++', 'desktop runtime',
            'uwp desktop', 'system update', 'windows store', 'store experience', 'app installer',
            'directx', 'directxtk', 'directxredist', 'visual c redist', 'msvc',
            'intel driver', 'amd driver', 'nvidia driver', 'realtek driver', 'driver support',
            'intel graphics command', 'amd software adrenalin', 'nvidia control panel',
            'intel management', 'intel rst', 'intel optane',
            'qualcomm driver', 'broadcom driver', 'killer network', 'killer wifi',
            'windows update', 'cumulative update', 'servicing stack', 'kb update',
            'surface firmware', 'surface dock', 'dell command', 'hp support assistant',
            'lenovo vantage', 'lenovo system update', 'asus armory crate system',
            'microsoft edge webview', 'webview2', 'webview2 runtime',
            'windows app runtime', 'winappsdk', 'win app sdk', 'windowsappruntime',
            'dotnet 6', 'dotnet 7', 'dotnet 8', 'dotnet 9',
            '.net 6', '.net 7', '.net 8', '.net 9', 'aspnetcore',
            'visual studio redistributable', 'vc++ redist', 'msvcr', 'msvcp',
            'powershell 7', 'powershell core', 'pwsh',
            'wsl2', 'windows subsystem', 'virtualization',
            'microsoft pc manager', 'pc manager', 'storage sense',
            'winpe', 'adk', 'deployment toolkit', 'mdt', 'intune', 'mdm',
            'sysinternals suite', 'dbghelp', 'vc runtime', 'opengl',
            'xna framework', 'xna', 'monogame', 'directx end-user',
            'dx installer', 'dxsetup'
        )
    }
}

}

<#
.SYNOPSIS
    Loads application settings from disk or returns defaults.

.DESCRIPTION
    Reads settings from the settings.json file and merges with default settings,
    ensuring all default categories are preserved. Creates a new settings file with
    defaults if none exists.
#>
function Read-SettingsFileBounded {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $stream = [System.IO.FileStream]::new(
        $Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
        ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
    $reader = $null
    try {
        if ($stream.Length -gt 10MB) { throw 'Settings file exceeds the 10 MiB limit.' }
        $reader = [System.IO.StreamReader]::new($stream, (New-Object System.Text.UTF8Encoding($false)))
        return $reader.ReadToEnd()
    }
    finally {
        if ($reader) { $reader.Dispose() } else { $stream.Dispose() }
    }
}

function Test-SettingsJsonShape {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$JsonObject)

    if (-not $JsonObject.PSObject.Properties['CategoryMappings']) { return $true }
    $mappings = $JsonObject.CategoryMappings
    if ($mappings -isnot [System.Management.Automation.PSCustomObject] -and
        $mappings -isnot [System.Collections.IDictionary]) {
        throw 'CategoryMappings must be a JSON object.'
    }
    foreach ($property in @($mappings.PSObject.Properties)) {
        # A category with a single keyword was written as a bare string by earlier versions
        # (the settings grid's pipeline unrolled one-element arrays). Accept it as a one-item list.
        if ($property.Value -isnot [System.Array] -and $property.Value -isnot [string]) {
            throw "CategoryMappings.$($property.Name) must be an array of strings."
        }
        foreach ($keyword in @($property.Value)) {
            if ($keyword -isnot [string]) { throw "CategoryMappings.$($property.Name) contains a non-string value." }
        }
    }
    if ($JsonObject.PSObject.Properties['DeletedCategories'] -and $null -ne $JsonObject.DeletedCategories) {
        if ($JsonObject.DeletedCategories -isnot [System.Array]) { throw 'DeletedCategories must be an array of strings.' }
        foreach ($category in @($JsonObject.DeletedCategories)) {
            if ($category -isnot [string]) { throw 'DeletedCategories contains a non-string value.' }
        }
    }
    return $true
}

<#
.SYNOPSIS
    Returns the categories the user removed in the settings grid.
.DESCRIPTION
    Save-Settings merges with the file on disk so concurrent writers keep each other's categories;
    an explicit removal therefore has to be passed as DeletedCategories or it would be merged back.
#>
function Get-RemovedSettingsCategory {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$OriginalItems,
        [Parameter(Mandatory)][System.Collections.IDictionary]$NewMappings
    )

    $kept = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($key in @($NewMappings.Keys)) { [void]$kept.Add([string]$key) }
    $removed = [System.Collections.Generic.List[string]]::new()
    foreach ($item in @($OriginalItems)) {
        if (-not $item -or [string]::IsNullOrWhiteSpace([string]$item.Key)) { continue }
        $name = ([string]$item.Key).Trim()
        if (-not $kept.Contains($name) -and -not $removed.Contains($name)) { $removed.Add($name) }
    }
    return , $removed.ToArray()
}

function Get-ApplicationSettings {
[CmdletBinding()]
[OutputType([System.Collections.Hashtable])]
param()

Write-Debug "Loading application settings."
$defaultSettings = Get-DefaultSettings

if (-not (Test-Path -LiteralPath $Script:State.SettingsFilePath)) {
    Write-Debug "No settings file found. Creating one with default values at $($Script:State.SettingsFilePath)."
    Save-Settings -Settings $defaultSettings
    return $defaultSettings
}

try {
    Write-Debug "Loading existing settings file from $($Script:State.SettingsFilePath)."
    $content = Read-SettingsFileBounded -Path $Script:State.SettingsFilePath
    $jsonObj = $content | ConvertFrom-Json -ErrorAction Stop
    $null = Test-SettingsJsonShape -JsonObject $jsonObj

    $deletedCategories = @()
    if ($jsonObj.PSObject.Properties['DeletedCategories'] -and $null -ne $jsonObj.DeletedCategories) {
        $deletedCategories = @($jsonObj.DeletedCategories)
    }

    $userSettings = @{}
    if ($jsonObj.PSObject.Properties['CategoryMappings']) {
        $userSettings['CategoryMappings'] = @{}
        foreach ($prop in $jsonObj.CategoryMappings.PSObject.Properties) {
            $userSettings['CategoryMappings'][$prop.Name] = @($prop.Value)
        }
    }

    $finalSettings = @{ CategoryMappings = @{} }
    foreach ($key in $defaultSettings.CategoryMappings.Keys) {
        if ($key -in $deletedCategories) { continue }
        $finalSettings.CategoryMappings[$key] = @() + $defaultSettings.CategoryMappings[$key]
    }

    if ($userSettings.CategoryMappings) {
        foreach ($key in $userSettings.CategoryMappings.Keys) {
            $finalSettings.CategoryMappings[$key] = @() + $userSettings.CategoryMappings[$key]
        }
    }

    Write-Debug "Settings loaded and merged successfully."
    return $finalSettings
}
catch {
    Write-LogMessage "Failed to load or parse settings.json. Using default settings." -Level Error
    return $defaultSettings
}

}

<#
.SYNOPSIS
    Saves application settings to disk.

.DESCRIPTION
    Writes the settings hashtable to settings.json using atomic file operations.
    Creates a backup of the existing file before overwriting. Validates that the
    settings directory is not a symlink to prevent security issues.

.PARAMETER Settings
    The settings hashtable to save.
#>
function Save-Settings {
[CmdletBinding()]
param([Parameter(Mandatory)][hashtable]$Settings, [switch]$PassThru)

$tempFile = $null
$mutex = $null
$acquired = $false
try {
    Write-Debug "Saving application settings to $($Script:State.SettingsFilePath)."
    $Script:State.SettingsFilePath = Test-SafePathPolicy -Path $Script:State.SettingsFilePath -AllowNonExisting
    $directory = Split-Path $Script:State.SettingsFilePath
    if (-not (Test-Path -LiteralPath $directory)) {
        $null = New-Item -Path $directory -ItemType Directory -Force
    }

    $settingsDir = Get-Item -LiteralPath $directory -Force -ErrorAction Stop
    if ($settingsDir.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "Settings directory is a symlink/junction, which may indicate a security issue. Aborting save."
    }

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try { $key = [BitConverter]::ToString($sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Script:State.SettingsFilePath.ToUpperInvariant()))).Replace('-', '') }
    finally { $sha256.Dispose() }
    $mutex = [System.Threading.Mutex]::new($false, "WinGetAppManagerSettings_$key")
    try { $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds(30)) }
    catch [System.Threading.AbandonedMutexException] { $acquired = $true }
    if (-not $acquired) { throw 'Timed out waiting for the settings lock.' }

    $toSave = @{}
    foreach ($settingKey in $Settings.Keys) { $toSave[$settingKey] = $Settings[$settingKey] }
    $deleted = [System.Collections.Generic.List[string]]::new()
    $mergedMappings = @{}
    if (Test-Path -LiteralPath $Script:State.SettingsFilePath) {
        try {
            $existingJson = (Read-SettingsFileBounded -Path $Script:State.SettingsFilePath) | ConvertFrom-Json -ErrorAction Stop
            $null = Test-SettingsJsonShape -JsonObject $existingJson
            foreach ($property in @($existingJson.CategoryMappings.PSObject.Properties)) {
                $mergedMappings[$property.Name] = @($property.Value)
            }
            if ($existingJson.PSObject.Properties['DeletedCategories']) {
                foreach ($category in @($existingJson.DeletedCategories)) { if ($category -is [string]) { [void]$deleted.Add($category) } }
            }
        }
        catch {
            Write-Debug "Existing settings could not be merged: $($_.Exception.Message)"
        }
    }

    $explicitCategories = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($Settings.ContainsKey('CategoryMappings')) {
        if ($Settings.CategoryMappings -isnot [System.Collections.IDictionary]) { throw 'CategoryMappings must be a dictionary.' }
        foreach ($key in @($Settings.CategoryMappings.Keys)) {
            $value = $Settings.CategoryMappings[$key]
            # A category with one keyword arrives as a bare string (pipelines unroll one-item arrays).
            if ($value -is [string]) { $value = @($value) }
            if ($value -isnot [System.Array]) { throw "CategoryMappings.$key must be an array of strings." }
            foreach ($keyword in @($value)) { if ($keyword -isnot [string]) { throw "CategoryMappings.$key contains a non-string value." } }
            $mergedMappings[$key] = @($value)
            [void]$explicitCategories.Add([string]$key)
        }
        $builtIn = (Get-DefaultSettings).CategoryMappings
        foreach ($category in @($builtIn.Keys)) {
            if (-not $Settings.CategoryMappings.Contains($category)) { [void]$deleted.Add($category) }
        }
    }
    if ($Settings.ContainsKey('DeletedCategories')) {
        foreach ($category in @($Settings.DeletedCategories)) { if ($category -is [string]) { [void]$deleted.Add($category) } }
    }
    # A category this save writes is live again, even if an earlier save deleted it (for example a
    # built-in category that the user removed and later re-created).
    $deleted = @($deleted | Where-Object { -not $explicitCategories.Contains($_) })
    if ($Settings.ContainsKey('CategoryMappings')) {
        foreach ($category in @($deleted)) { [void]$mergedMappings.Remove($category) }
        $toSave['CategoryMappings'] = $mergedMappings
    }
    $toSave['DeletedCategories'] = @($deleted | Sort-Object -Unique)

    $json = $toSave | ConvertTo-Json -Depth 10
    $tempFile = $Script:State.SettingsFilePath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    $stream = [System.IO.FileStream]::new($tempFile, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    $writer = [System.IO.StreamWriter]::new($stream, (New-Object System.Text.UTF8Encoding($false)))
    try {
        $writer.Write($json)
        $writer.Flush()
        $stream.Flush($true)
    }
    finally {
        $writer.Dispose()
        $stream.Dispose()
    }

    if (Test-Path -LiteralPath $Script:State.SettingsFilePath) {
        $backupFile = "$($Script:State.SettingsFilePath).bak"
        Copy-Item -LiteralPath $Script:State.SettingsFilePath -Destination $backupFile -Force -ErrorAction Stop
    }
    Move-Item -LiteralPath $tempFile -Destination $Script:State.SettingsFilePath -Force -ErrorAction Stop
    $tempFile = $null
    Write-Debug "Settings saved successfully (atomic write)."
    if ($PassThru) { return $true }
}
catch {
    if ($tempFile -and (Test-Path -LiteralPath $tempFile)) {
        Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
    }
    Write-LogMessage "Failed to save settings: $($_.Exception.Message)" -Level Error -ShowPopup $true
    if ($PassThru) { return $false }
}
finally {
    if ($acquired) { $mutex.ReleaseMutex() }
    if ($mutex) { $mutex.Dispose() }
}

}

<#
.SYNOPSIS
    Displays the settings configuration window.

.DESCRIPTION
    Opens a WPF window allowing users to edit category keyword mappings. Provides
    real-time validation, add/remove category functionality, and reset capability.
    Changes can be applied without closing or saved and closed.
#>
function Show-SettingsWindow {
[CmdletBinding()]
param()

try {
    Write-Debug "Opening settings window."
    $settingsWindow = New-Object System.Windows.Window -Property @{
        Title                 = "Application Categories & Rules"
        Width                 = 800
        Height                = 600
        MinWidth              = 700
        MinHeight             = 500
        WindowStartupLocation = "CenterOwner"
        Owner                 = $Script:State.GUI.Window
    }
    if (Get-Command Initialize-FluentDialogWindow -ErrorAction SilentlyContinue) {
        Initialize-FluentDialogWindow -Window $settingsWindow -AccessibleName 'Application category rules'
    }

    $mainGrid = New-Object System.Windows.Controls.Grid -Property @{ Margin = "$([AppConfiguration]::Spacing.M)" }
    $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null
    $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" })) | Out-Null
    $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null
    $settingsWindow.Content = $mainGrid

    # Cache a single BrushConverter for all color conversions in this dialog
    $brushConv = [System.Windows.Media.BrushConverter]::new()
    $effectiveColors = [AppConfiguration]::GetEffectiveColors()

    $helpCard = New-Object System.Windows.Controls.Border -Property @{
        Background = $brushConv.ConvertFromString($effectiveColors.CategoryBadge)
        BorderBrush = $brushConv.ConvertFromString($effectiveColors.Primary)
        BorderThickness = "1"; CornerRadius = "8"; Padding = "$([AppConfiguration]::Spacing.SM)"; Margin = "0,0,0,$([AppConfiguration]::Spacing.M)"
    }
    $helpText = New-Object System.Windows.Controls.TextBlock -Property @{
        TextWrapping = "Wrap"
        FontSize     = [AppConfiguration]::Typography.Caption
        Text         = "Keywords in each category are matched against app names and IDs. Edit, add, or remove categories below -- changes apply after Save."
    }
    $helpCard.Child = $helpText
    [System.Windows.Controls.Grid]::SetRow($helpCard, 0)
    $mainGrid.Children.Add($helpCard) | Out-Null

    $dataGrid = New-Object System.Windows.Controls.DataGrid -Property @{
        CanUserAddRows = $false; CanUserDeleteRows = $true; AutoGenerateColumns = $false
        GridLinesVisibility = "Horizontal"; HeadersVisibility = "Column"
        RowHeight = [double]::NaN   # auto-height -- rows expand to fit wrapped keywords
    }
    $dataGrid.SelectionMode = [System.Windows.Controls.DataGridSelectionMode]::Single
    $dataGrid.AlternatingRowBackground = $brushConv.ConvertFromString($effectiveColors.SurfaceSecondary)
    $dataGrid.RowBackground = $brushConv.ConvertFromString($effectiveColors.CardBackground)
    $dataGrid.HorizontalGridLinesBrush = $brushConv.ConvertFromString($effectiveColors.Border)
    $headerStyle = New-Object System.Windows.Style([System.Windows.Controls.Primitives.DataGridColumnHeader])
    $headerStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::BackgroundProperty, $brushConv.ConvertFromString($effectiveColors.Surface)))) | Out-Null
    $headerStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::ForegroundProperty, $brushConv.ConvertFromString($effectiveColors.TextPrimary)))) | Out-Null
    $headerStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::FontWeightProperty, [System.Windows.FontWeights]::SemiBold))) | Out-Null
    $headerStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::PaddingProperty, (New-Object System.Windows.Thickness 8, 10, 8, 10)))) | Out-Null
    $headerStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::BorderBrushProperty, $brushConv.ConvertFromString($effectiveColors.Border)))) | Out-Null
    $headerStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::BorderThicknessProperty, (New-Object System.Windows.Thickness 0, 0, 0, 1)))) | Out-Null
    $headerStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::HorizontalContentAlignmentProperty, [System.Windows.HorizontalAlignment]::Left))) | Out-Null
    $dataGrid.ColumnHeaderStyle = $headerStyle
    [System.Windows.Controls.Grid]::SetRow($dataGrid, 1)
    $mainGrid.Children.Add($dataGrid) | Out-Null

    # Color swatch column -- shows the category's assigned color as a small rounded rectangle
    $swatchColumn = New-Object System.Windows.Controls.DataGridTemplateColumn -Property @{
        Header = ""; Width = 26; IsReadOnly = $true; CanUserResize = $false; CanUserReorder = $false
    }
    $swatchCellTemplate = New-Object System.Windows.DataTemplate
    $swatchRectFactory = New-Object System.Windows.FrameworkElementFactory([System.Windows.Shapes.Rectangle])
    $swatchRectFactory.SetValue([System.Windows.Shapes.Rectangle]::WidthProperty, [double]12)
    $swatchRectFactory.SetValue([System.Windows.Shapes.Rectangle]::HeightProperty, [double]12)
    $swatchRectFactory.SetValue([System.Windows.Shapes.Rectangle]::RadiusXProperty, [double]2)
    $swatchRectFactory.SetValue([System.Windows.Shapes.Rectangle]::RadiusYProperty, [double]2)
    $swatchRectFactory.SetBinding([System.Windows.Shapes.Rectangle]::FillProperty, (New-Object System.Windows.Data.Binding "SwatchBrush"))
    $swatchRectFactory.SetValue([System.Windows.FrameworkElement]::MarginProperty, (New-Object System.Windows.Thickness 8, 10, 8, 0))
    $swatchRectFactory.SetValue([System.Windows.FrameworkElement]::VerticalAlignmentProperty, [System.Windows.VerticalAlignment]::Top)
    $swatchCellTemplate.VisualTree = $swatchRectFactory
    $swatchColumn.CellTemplate = $swatchCellTemplate
    $swatchCellStyle = New-Object System.Windows.Style([System.Windows.Controls.DataGridCell])
    $swatchCellStyle.Setters.Add((New-Object System.Windows.Setter(
        [System.Windows.Controls.Control]::VerticalContentAlignmentProperty,
        [System.Windows.VerticalAlignment]::Top))) | Out-Null
    $swatchColumn.CellStyle = $swatchCellStyle

    $categoryColumn = New-Object System.Windows.Controls.DataGridTextColumn -Property @{
        Header = "Category";
        Binding = (New-Object System.Windows.Data.Binding "Key");
        Width = 175
    }
    $categoryColumn.Binding.Mode = [System.Windows.Data.BindingMode]::TwoWay
    # Top-align the category name so it reads with the first keyword line when rows are tall
    $catColStyle = New-Object System.Windows.Style([System.Windows.Controls.TextBlock])
    $catColStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.FrameworkElement]::VerticalAlignmentProperty, [System.Windows.VerticalAlignment]::Top))) | Out-Null
    $catColStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.TextBlock]::PaddingProperty, (New-Object System.Windows.Thickness 4, 8, 4, 8)))) | Out-Null
    $categoryColumn.ElementStyle = $catColStyle

    # Keywords column -- uses a template so text wraps and rows auto-expand
    $valueColumn = New-Object System.Windows.Controls.DataGridTemplateColumn -Property @{
        Header = "Keywords (comma-separated)"; Width = "*"
    }

    # Display template: read-only TextBlock with wrapping
    $displayTemplate = New-Object System.Windows.DataTemplate
    $tbFactory = New-Object System.Windows.FrameworkElementFactory([System.Windows.Controls.TextBlock])
    $tbFactory.SetBinding([System.Windows.Controls.TextBlock]::TextProperty, (New-Object System.Windows.Data.Binding "Value"))
    $tbFactory.SetValue([System.Windows.Controls.TextBlock]::TextWrappingProperty, [System.Windows.TextWrapping]::Wrap)
    $tbFactory.SetValue([System.Windows.Controls.TextBlock]::PaddingProperty, (New-Object System.Windows.Thickness 4, 8, 4, 8))
    $tbFactory.SetValue([System.Windows.FrameworkElement]::VerticalAlignmentProperty, [System.Windows.VerticalAlignment]::Top)
    $displayTemplate.VisualTree = $tbFactory
    $valueColumn.CellTemplate = $displayTemplate

    # Edit template: multi-line TextBox with wrapping, binds TwoWay so edits persist
    $editTemplate = New-Object System.Windows.DataTemplate
    $txFactory = New-Object System.Windows.FrameworkElementFactory([System.Windows.Controls.TextBox])
    $editBinding = New-Object System.Windows.Data.Binding "Value"
    $editBinding.Mode = [System.Windows.Data.BindingMode]::TwoWay
    $editBinding.UpdateSourceTrigger = [System.Windows.Data.UpdateSourceTrigger]::PropertyChanged
    $txFactory.SetBinding([System.Windows.Controls.TextBox]::TextProperty, $editBinding)
    $txFactory.SetValue([System.Windows.Controls.TextBox]::TextWrappingProperty, [System.Windows.TextWrapping]::Wrap)
    $txFactory.SetValue([System.Windows.Controls.TextBox]::AcceptsReturnProperty, $false)
    $txFactory.SetValue([System.Windows.Controls.TextBox]::MinHeightProperty, [double]60)
    $txFactory.SetValue([System.Windows.Controls.TextBox]::MaxHeightProperty, [double]200)
    $txFactory.SetValue([System.Windows.Controls.TextBox]::VerticalScrollBarVisibilityProperty, [System.Windows.Controls.ScrollBarVisibility]::Auto)
    $txFactory.SetValue([System.Windows.Controls.TextBox]::BorderThicknessProperty, (New-Object System.Windows.Thickness 0))
    $txFactory.SetValue([System.Windows.FrameworkElement]::VerticalAlignmentProperty, [System.Windows.VerticalAlignment]::Stretch)
    $editTemplate.VisualTree = $txFactory
    $valueColumn.CellEditingTemplate = $editTemplate

    # Edit affordance: IBeam cursor + hover border tell the user cells are double-click-editable
    $keywordsColors = [AppConfiguration]::GetEffectiveColors()
    $keywordsCellStyle = New-Object System.Windows.Style([System.Windows.Controls.DataGridCell])
    $keywordsCellStyle.Setters.Add((New-Object System.Windows.Setter(
        [System.Windows.FrameworkElement]::CursorProperty,
        [System.Windows.Input.Cursors]::IBeam))) | Out-Null
    $keywordsHoverTrigger = New-Object System.Windows.Trigger
    $keywordsHoverTrigger.Property = [System.Windows.UIElement]::IsMouseOverProperty
    $keywordsHoverTrigger.Value = $true
    $keywordsHoverTrigger.Setters.Add((New-Object System.Windows.Setter(
        [System.Windows.Controls.Control]::BorderBrushProperty,
        $brushConv.ConvertFromString($keywordsColors.Border)))) | Out-Null
    $keywordsHoverTrigger.Setters.Add((New-Object System.Windows.Setter(
        [System.Windows.Controls.Control]::BorderThicknessProperty,
        (New-Object System.Windows.Thickness 1)))) | Out-Null
    $keywordsCellStyle.Triggers.Add($keywordsHoverTrigger) | Out-Null
    $valueColumn.CellStyle = $keywordsCellStyle

    $dataGrid.Columns.Add($swatchColumn) | Out-Null
    $dataGrid.Columns.Add($categoryColumn) | Out-Null
    $dataGrid.Columns.Add($valueColumn) | Out-Null

    $items = [System.Collections.ObjectModel.ObservableCollection[PSObject]]::new()
    $Script:State.CategoryMappings.GetEnumerator() | Sort-Object Name | ForEach-Object {
        $catName = $_.Name
        $catStyle = [AppConfiguration]::CategoryStyles[$catName]
        $catColor = if ($catStyle -and $catStyle.Color) { $catStyle.Color } else { "#8A8886" }
        $catBrush = $null
        try { $catBrush = $brushConv.ConvertFromString($catColor) } catch {
            Write-Debug "Failed to convert color '$catColor' for category '$catName': $($_.Exception.Message)"
        }
        $items.Add([PSCustomObject]@{ Key = $catName; Value = $_.Value -join ", "; SwatchBrush = $catBrush }) | Out-Null
    }
    $dataGrid.ItemsSource = $items
    $dataGrid.Tag = $items

    # Real-time validation status label
    $validationLabel = New-Object System.Windows.Controls.TextBlock -Property @{
        Foreground = $brushConv.ConvertFromString($effectiveColors.TextSecondary)
        FontSize = [AppConfiguration]::Typography.SmallCaption; Margin = "0,$([AppConfiguration]::Spacing.XS),0,0"; TextWrapping = "Wrap"
        Text = "All entries are valid."
    }
    [System.Windows.Controls.Grid]::SetRow($validationLabel, 2)
    $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null

    # Real-time validation on cell edit
    $dataGrid.Add_CellEditEnding({
        # Validate after the edit commits
        $dg = $this
        $dg.Dispatcher.BeginInvoke([Action]{
            $issues = @()
            $seenKeys = @{}
            foreach ($item in $dg.Tag) {
                if ($item -and -not [string]::IsNullOrWhiteSpace($item.Key)) {
                    $key = $item.Key.Trim()
                    # Strict validation to prevent regex injection
                    if ($key -notmatch '^[a-zA-Z0-9][a-zA-Z0-9\s\-]*$') {
                        $issues += "'$key' has invalid characters. Must start with alphanumeric and contain only letters, numbers, spaces, and hyphens."
                    }
                    if ($seenKeys.ContainsKey($key)) {
                        $issues += "'$key' is duplicated"
                    }
                    $seenKeys[$key] = $true
                    if ([string]::IsNullOrWhiteSpace($item.Value)) {
                        $issues += "'$key' has no keywords"
                    }
                }
            }
            if ($issues.Count -gt 0) {
                $validationLabel.Text = "Issues: $($issues -join '; ')"
                $validationLabel.Foreground = $brushConv.ConvertFromString($effectiveColors.WarningText)
            } else {
                $validationLabel.Text = "All entries are valid."
                $validationLabel.Foreground = $brushConv.ConvertFromString($effectiveColors.SuccessText)
            }
        }) | Out-Null
    })

    $buttonRow = New-Object System.Windows.Controls.DockPanel -Property @{
        Margin = "0,$([AppConfiguration]::Spacing.M),0,0"; LastChildFill = $false
    }
    [System.Windows.Controls.Grid]::SetRow($buttonRow, 3)
    $mainGrid.Children.Add($validationLabel) | Out-Null
    $mainGrid.Children.Add($buttonRow) | Out-Null

    $addCategoryBtn = New-Object System.Windows.Controls.Button -Property @{
        Content = "+ Add Category"; Padding = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"
        ToolTip = "Append a new category row to the table"
    }
    [System.Windows.Controls.DockPanel]::SetDock($addCategoryBtn, "Left")
    $buttonRow.Children.Add($addCategoryBtn) | Out-Null
    $addCategoryBtn.Add_Click({
        $items.Add([PSCustomObject]@{ Key = "NewCategory"; Value = "keyword1, keyword2"; SwatchBrush = $null }) | Out-Null
        $newIdx = $items.Count - 1
        $dataGrid.SelectedItem = $items[$newIdx]
        $dataGrid.ScrollIntoView($items[$newIdx])
        # Put the Category cell into edit mode immediately so the user can type the name right away
        $dataGrid.CurrentCell = New-Object System.Windows.Controls.DataGridCellInfo($items[$newIdx], $categoryColumn)
        $dataGrid.BeginEdit()
    })

    $buttonPanel = New-Object System.Windows.Controls.StackPanel -Property @{
        Orientation = "Horizontal"
    }
    [System.Windows.Controls.DockPanel]::SetDock($buttonPanel, "Right")
    $buttonRow.Children.Add($buttonPanel) | Out-Null

    # Add Apply and Reset buttons
    $originalItems = @(foreach ($item in $items) {
        [PSCustomObject]@{ Key = $item.Key; Value = $item.Value; SwatchBrush = $item.SwatchBrush }
    })

    $resetButton = New-Object System.Windows.Controls.Button -Property @{
        Content  = "Reset"
        Padding  = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.S),0"
        ToolTip = "Revert all changes to the last saved state"
    }
    $applyButton = New-Object System.Windows.Controls.Button -Property @{
        Content   = "Apply"
        Padding   = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.S),0"
        ToolTip = "Apply changes without closing"
    }
    $saveButton = New-Object System.Windows.Controls.Button -Property @{
        Content   = "Save and Close"
        IsDefault = $true
        Padding   = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.S),0"
    }
    $cancelButton = New-Object System.Windows.Controls.Button -Property @{
        Content  = "Cancel"
        IsCancel = $true
        Padding  = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"
    }
    if ($Script:State.GUI.Window -and $Script:State.GUI.Window.Resources) {
        try {
            $addCategoryBtn.Style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.SecondaryButton)
            $resetButton.Style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.SecondaryButton)
            $applyButton.Style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.SecondaryButton)
            $saveButton.Style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.ModernButton)
            $cancelButton.Style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.SecondaryButton)
        } catch {
            Write-Debug "Failed to apply button styles: $($_.Exception.Message)"
        }
    }
    $buttonPanel.Children.Add($resetButton) | Out-Null
    $buttonPanel.Children.Add($applyButton) | Out-Null
    $buttonPanel.Children.Add($saveButton) | Out-Null
    $buttonPanel.Children.Add($cancelButton) | Out-Null

    # Reset button handler - reverts all changes
    $resetButton.Add_Click({
        $items.Clear()
        foreach ($item in $originalItems) {
            $items.Add([PSCustomObject]@{ Key = $item.Key; Value = $item.Value; SwatchBrush = $item.SwatchBrush }) | Out-Null
        }
        $dataGrid.ItemsSource = $null
        $dataGrid.ItemsSource = $items
        $validationLabel.Text = "All entries are valid."
        $validationLabel.Foreground = $brushConv.ConvertFromString($effectiveColors.SuccessText)
        Write-Debug "Settings reset to last saved state."
    })

    # Apply button handler - saves without closing
    $applyButton.Add_Click({
        try {
            $newMappings = @{}
            $duplicateCategories = @()
            $emptyCategories = @()
            foreach ($item in $items) {
                if ($item -and -not [string]::IsNullOrWhiteSpace($item.Key) -and -not [string]::IsNullOrWhiteSpace($item.Value)) {
                    $categoryName = $item.Key.Trim()
                    if ($categoryName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9\s\-]*$') {
                        $emptyCategories += "'$categoryName' (invalid characters)"
                        continue
                    }
                    if ($newMappings.ContainsKey($categoryName)) {
                        $duplicateCategories += $categoryName
                        continue
                    }
                    $values = @($item.Value.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
                    if ($values.Count -gt 0) {
                        $newMappings[$categoryName] = $values
                    } else {
                        $emptyCategories += "'$categoryName' (no keywords)"
                    }
                } elseif ($item -and -not [string]::IsNullOrWhiteSpace($item.Key) -and [string]::IsNullOrWhiteSpace($item.Value)) {
                    $emptyCategories += "'$($item.Key.Trim())' (no keywords)"
                }
            }

            if ($emptyCategories.Count -gt 0) {
                [System.Windows.MessageBox]::Show(
                    "The following categories have issues: $($emptyCategories -join '; '). Please fix them before applying.",
                    "Validation Error", "OK", "Warning"
                )
                return
            }

            if ($duplicateCategories.Count -gt 0) {
                [System.Windows.MessageBox]::Show(
                    "Duplicate category names found: $($duplicateCategories -join ', '). Please use unique names.",
                    "Validation Error", "OK", "Warning"
                )
                return
            }

            $removedCategories = Get-RemovedSettingsCategory -OriginalItems $originalItems -NewMappings $newMappings
            $saved = Save-Settings -Settings @{ CategoryMappings = $newMappings; DeletedCategories = $removedCategories } -PassThru
            if (-not $saved) { return }
            $Script:State.CategoryMappings = $newMappings
            Initialize-CategoryPatterns -CategoryMappings $newMappings

            Write-LogMessage "Settings applied successfully." -Level Success
            [void](Start-ApplicationDatabaseBackgroundRefresh -ReasonMessage "Refreshing application database after settings changes..." -ShowProgressIndicator)
        }
        catch {
            Write-LogMessage "Error applying settings: $($_.Exception.Message)" -Level Error -ShowPopup $true
        }
    })

    $saveButton.Add_Click({
        try {
            $newMappings = @{}
            $duplicateCategories = @()
            $items = $dataGrid.Tag
            $emptyCategories = @()
            foreach ($item in $items) {
                if ($item -and -not [string]::IsNullOrWhiteSpace($item.Key) -and -not [string]::IsNullOrWhiteSpace($item.Value)) {
                    $categoryName = $item.Key.Trim()
                    # Strict validation to prevent regex injection
                    if ($categoryName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9\s\-]*$') {
                        $emptyCategories += "'$categoryName' (invalid characters - must start with alphanumeric, contain only letters, numbers, spaces, and hyphens)"
                        continue
                    }
                    if ($newMappings.ContainsKey($categoryName)) {
                        $duplicateCategories += $categoryName
                        continue
                    }
                    $values = @($item.Value.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
                    if ($values.Count -gt 0) {
                        $newMappings[$categoryName] = $values
                    } else {
                        $emptyCategories += "'$categoryName' (no keywords)"
                    }
                } elseif ($item -and -not [string]::IsNullOrWhiteSpace($item.Key) -and [string]::IsNullOrWhiteSpace($item.Value)) {
                    $emptyCategories += "'$($item.Key.Trim())' (no keywords)"
                }
            }

            if ($emptyCategories.Count -gt 0) {
                [System.Windows.MessageBox]::Show(
                    "The following categories have issues: $($emptyCategories -join '; '). Please fix them before saving.",
                    "Validation Error", "OK", "Warning"
                )
                return
            }

            if ($duplicateCategories.Count -gt 0) {
                [System.Windows.MessageBox]::Show(
                    "Duplicate category names found: $($duplicateCategories -join ', '). Please use unique names.",
                    "Validation Error", "OK", "Warning"
                )
                return
            }

            $removedCategories = Get-RemovedSettingsCategory -OriginalItems $originalItems -NewMappings $newMappings
            $saved = Save-Settings -Settings @{ CategoryMappings = $newMappings; DeletedCategories = $removedCategories } -PassThru
            if (-not $saved) { return }
            $Script:State.CategoryMappings = $newMappings
            Initialize-CategoryPatterns -CategoryMappings $newMappings

            Write-LogMessage "Settings saved. Refreshing database to apply new rules." -Level Success
            [void](Start-ApplicationDatabaseBackgroundRefresh -ReasonMessage "Refreshing application database after settings changes..." -ShowProgressIndicator)
            $settingsWindow.DialogResult = $true
            $settingsWindow.Close()
        }
        catch {
            Write-LogMessage "Error saving settings: $($_.Exception.Message)" -Level Error -ShowPopup $true
        }
    })

    $null = $settingsWindow.ShowDialog()
}
catch {
    Write-LogMessage "Failed to open settings window: $($_.Exception.Message)" -Level Error -ShowPopup $true
}

}

#endregion 6 Settings and Configuration Management
