######################################################################
# СКРИПТ АГЕНТА WINDOWS (winagent.ps1)
# QwertyK v2.0
######################################################################

param (
    [string]$TargetIp,
    [switch]$DebugMode,
    [string]$DebugLog = "C:\QwertyK_script_debug.log"
)

$MaxFailedPings = 5            # количество неудачных проверок подряд до предупреждения
$GracePeriodSeconds = 30       # время на чтение сообщения перед блокировкой
$CheckIntervalSeconds = 5      # пауза между итерациями цикла (сек)

# подключение Windows API для работы с сессиями, сообщениями и блокировкой
$Signature = @"
public enum WTS_CONNECTSTATE_CLASS { WTSActive = 0 }
public enum WTS_INFO_CLASS { WTSConnectState = 8 }

public enum TOKEN_INFORMATION_CLASS { TokenLinkedToken = 19 }

[DllImport("kernel32.dll")]
public static extern int WTSGetActiveConsoleSessionId();

[DllImport("wtsapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern bool WTSQuerySessionInformation(
    IntPtr hServer,
    int SessionId,
    WTS_INFO_CLASS WTSInfoClass,
    out IntPtr ppBuffer,
    out int pBytesReturned
);

[DllImport("wtsapi32.dll")]
public static extern void WTSFreeMemory(IntPtr pMemory);

[DllImport("wtsapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern bool WTSSendMessage(
    IntPtr hServer,
    int SessionId,
    string pTitle,
    int TitleLength,
    string pMessage,
    int MessageLength,
    int Style,
    int Timeout,
    out int pResponse,
    bool bWait
);

[DllImport("wtsapi32.dll", SetLastError = true)]
public static extern bool WTSDisconnectSession(
    IntPtr hServer,
    int SessionId,
    bool bWait
);

// используем для проверки блокировки (LogonUI.exe), т.к. WTSSessionInfoEx (код 29)
// возвращает пустой буфер при остановленной службе TermService и в домашних редакциях Windows
[DllImport("wtsapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern bool WTSEnumerateProcesses(
    IntPtr hServer,
    int Reserved,
    int Version,
    out IntPtr ppProcessInfo,
    out int pCount
);

[DllImport("wtsapi32.dll", SetLastError = true)]
public static extern bool WTSQueryUserToken(int SessionId, out IntPtr phToken);

[DllImport("advapi32.dll", SetLastError = true)]
public static extern bool GetTokenInformation(
    IntPtr TokenHandle,
    TOKEN_INFORMATION_CLASS TokenInformationClass,
    out IntPtr TokenInformation,
    int TokenInformationLength,
    out int ReturnLength
);

[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool CloseHandle(IntPtr hObject);

[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
public struct WTS_PROCESS_INFO {
    public int SessionId;
    public int ProcessId;
    public string pProcessName;
    public IntPtr pUserSid;
}

"@
if (-not ([System.Management.Automation.PSTypeName]'Win32.WTSApi').Type) {
    Add-Type -MemberDefinition $Signature -Name "WTSApi" -Namespace "Win32"
}
$WTS = [Win32.WTSApi]

$IsAdmin = $false
$count = 0

function Get-SessionUserInfo {
    param([int]$SessionId)
    $result = @{ UserName = $null; IsAdmin = $false }
    $hToken = [IntPtr]::Zero

    if ($WTS::WTSQueryUserToken($SessionId, [ref]$hToken)) {
        $hLinkedToken = [IntPtr]::Zero
        $retLen = 0
        $identity = $null

        try {
            # если UAC включен, основной токен урезан - проверяем связанный повышенный токен (19 = TokenLinkedToken), иначе основной
            if ($WTS::GetTokenInformation($hToken, [Win32.WTSApi+TOKEN_INFORMATION_CLASS]::TokenLinkedToken, [ref]$hLinkedToken, [IntPtr]::Size, [ref]$retLen) -and $hLinkedToken -ne [IntPtr]::Zero) {
                $identity = New-Object System.Security.Principal.WindowsIdentity($hLinkedToken)
            }
            else {
                $identity = New-Object System.Security.Principal.WindowsIdentity($hToken)
            }

            $result.UserName = $identity.Name
            $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
            $result.IsAdmin = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
        }
        finally {
            if ($null -ne $identity) { $identity.Dispose() }
            if ($hLinkedToken -ne [IntPtr]::Zero) { $null = $WTS::CloseHandle($hLinkedToken) }
            $null = $WTS::CloseHandle($hToken)
        }
    }
    return $result
}

function Test-SessionLocked {
    param([int]$SessionId)
    $pInfo = [IntPtr]::Zero
    $procCount = 0
    $isLocked = $false

    $structType = [Win32.WTSApi+WTS_PROCESS_INFO]
    $structSize = [System.Runtime.InteropServices.Marshal]::SizeOf([type]$structType)

    if ($WTS::WTSEnumerateProcesses([IntPtr]::Zero, 0, 1, [ref]$pInfo, [ref]$procCount)) {
        try {
            for ($i = 0; $i -lt $procCount; $i++) {
                # для старых версий PowerShell не работает Is64BitProcess для проверки x64 архитектуры поэтому так
                $ptr = if ([IntPtr]::Size -eq 4) {
                    [IntPtr]([int]($pInfo.ToInt32() + ($i * $structSize)))
                }
                else {
                    [IntPtr]($pInfo.ToInt64() + ($i * $structSize))
                }
                $procInfo = [System.Runtime.InteropServices.Marshal]::PtrToStructure($ptr, [type]$structType)

                if ($procInfo.SessionId -eq $SessionId -and $procInfo.pProcessName -eq "LogonUI.exe") {
                    $isLocked = $true
                    break
                }
            }
        }
        finally {
            if ($pInfo -ne [IntPtr]::Zero) {
                $WTS::WTSFreeMemory($pInfo)
            }
        }
    }
    return $isLocked
}

$Ping = New-Object System.Net.NetworkInformation.Ping
$PingBuffer = New-Object byte[] 70

while ($true) {
    $IsNonAdminActive = $false
    $CurrentUser = $null
    $SessionState = -1
    $SessionFlags = -1
    $PingText = "N/A"
    $EventText = ""
    $ActiveSessionId = $WTS::WTSGetActiveConsoleSessionId()

    # проверяем, что есть активная консольная сессия (0xFFFFFFFF = -1 означает отсутствие сессии)
    if ($ActiveSessionId -ge 0) {
        $Buffer = [IntPtr]::Zero
        $BytesReturned = 0

        # проверяем, что сессия активна: 0 = Active
        if ($WTS::WTSQuerySessionInformation([IntPtr]::Zero, $ActiveSessionId, [Win32.WTSApi+WTS_INFO_CLASS]::WTSConnectState, [ref]$Buffer, [ref]$BytesReturned)) {
            try {
                $SessionState = [Win32.WTSApi+WTS_CONNECTSTATE_CLASS][System.Runtime.InteropServices.Marshal]::ReadInt32($Buffer)
            }
            finally {
                $WTS::WTSFreeMemory($Buffer)
            }

            $IsLocked = Test-SessionLocked -SessionId $ActiveSessionId
            $SessionFlags = if ($IsLocked) { 0 } else { 1 }

            if ($SessionState -eq [Win32.WTSApi+WTS_CONNECTSTATE_CLASS]::WTSActive -and -not $IsLocked) {
                $UserInfo = Get-SessionUserInfo -SessionId $ActiveSessionId
                $CurrentUser = $UserInfo.UserName
                $IsAdmin = $UserInfo.IsAdmin

                if (-not [string]::IsNullOrWhiteSpace($CurrentUser) -and -not $IsAdmin) {
                    $IsNonAdminActive = $true
                }
            }
        }
    }

    if (-not $IsNonAdminActive) {
        # экран заблокирован или активен Администратор
        $count = 0
    }
    else {
        # активен обычный пользователь ($CurrentUser в сессии $ActiveSessionId)
        $PingSuccess = $false
        $IsInvalidTtl = $false
        try {
            $Reply = $Ping.Send($TargetIp, 1000, $PingBuffer)
            $PingSuccess = ($Reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success)

            if ($PingSuccess) {
                $ActualTtl = if ($null -ne $Reply.Options) { $Reply.Options.Ttl } else { "N/A" }
                $PingText = "OK ($($Reply.RoundtripTime)ms, TTL: $ActualTtl)"

                if ($null -eq $Reply.Options -or $Reply.Options.Ttl -notin 161..191) {
                    $IsInvalidTtl = $true
                }
            }
            else {
                $PingText = "$($Reply.Status)"
            }
        }
        catch {
            $PingSuccess = $false
            $PingText = "Error"
        }

        if (-not $PingSuccess -or $IsInvalidTtl) {
            $count++
        }
        else {
            $count = 0
        }

        if ($count -ge $MaxFailedPings) {
            $count = 0

            $Title = "Внимание"
            if ($IsInvalidTtl) {
                $Message = "Устройство не найдено в списке разрешенных. Проверьте адресный лист."
            }
            else {
                $Message = "Время закончилось. Продолжить можно будет после перерыва."
            }

            $Message += "`r`n`r`nСеанс завершится через $GracePeriodSeconds секунд или при нажатии на кнопку ОК."

            $Response = 0

            # MB_TOPMOST | MB_ICONWARNING | MB_OK
            $MsgBoxStyle = 0x00040000 -bor 0x00000030

            $null = $WTS::WTSSendMessage([IntPtr]::Zero, $ActiveSessionId, $Title, $Title.Length * 2, $Message, $Message.Length * 2, $MsgBoxStyle, $GracePeriodSeconds, [ref]$Response, $true)

            # отключаем сессию сразу после нажатия ОК или истечения таймера
            $null = $WTS::WTSDisconnectSession([IntPtr]::Zero, $ActiveSessionId, $false)

            $EventText = " | >>> ОТКЛЮЧЕНИЕ СЕССИИ (Response: $Response, InvalidTTL: $IsInvalidTtl) <<<"
        }
    }
    if ($DebugMode) {
        $Time = Get-Date -Format "HH:mm:ss"
        $StatusText = if ($IsNonAdminActive) { "Обычный пользователь (Активен)" } else { "Заблокирован / Админ / Нет сессии" }
        $UserText = if ($CurrentUser) { "$CurrentUser (Admin: $IsAdmin)" } else { "N/A" }
        $LogLine = "[$Time] Session: $ActiveSessionId | State: $SessionState, Flags: $SessionFlags | User: $UserText | Mode: $StatusText | Ping: $PingText | Fails: $count/$MaxFailedPings$EventText"

        Write-Output $LogLine
        $LogLine | Out-File $DebugLog -Append -Encoding UTF8
    }

    Start-Sleep -Seconds $CheckIntervalSeconds
}