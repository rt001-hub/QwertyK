@echo off
chcp 866 >nul

:: автоматический запрос прав админа
fltmc >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

:: подготовка временного файла .ps1
set "TEMP_PS1=%TEMP%\QwertyK.ps1"

:: извлекаем код PowerShell во временный файл
powershell -NoProfile -Command ^
    "$content = Get-Content -LiteralPath '%~f0' -Encoding UTF8;" ^
    "$markerIndex = [Array]::IndexOf($content, '###_POWERSHELL_CODE_START_###');" ^
    "if ($markerIndex -ge 0) {" ^
    "    [string[]]$psCode = $content[($markerIndex + 1)..($content.Length - 1)];" ^
    "    [System.IO.File]::WriteAllLines('%TEMP_PS1%', $psCode, (New-Object System.Text.UTF8Encoding($true)));" ^
    "}"

:: настраиваем кодировку консоли и запускаем скрипт из временного файла
if exist "%TEMP_PS1%" (
    powershell -NoProfile -ExecutionPolicy Bypass -Command "[Console]::OutputEncoding = [Console]::InputEncoding = [System.Text.Encoding]::GetEncoding(866); & '%TEMP_PS1%'"
    del /f /q "%TEMP_PS1%" >nul 2>&1
) else (
    echo Ошибка распаковки встроенного скрипта!
    pause
)
exit /b

###_POWERSHELL_CODE_START_###
# QwertyK v1.4 #

####################################### УСТАНОВКА #######################################
# запустите скрипт из проводника
# следуйте инструкциям на экране
# готово
#########################################################################################

param (
    [switch]$Agent,
    [string]$TargetIp,
    [switch]$DebugMode,
    [string]$DebugLog = "C:\QwertyK_script_debug.log"
)

# ================= НАСТРОЙКИ =================
$MaxFailedPings = 5            # количество неудачных проверок подряд до предупреждения
$GracePeriodSeconds = 30       # время на чтение сообщения перед блокировкой
$CheckIntervalSeconds = 5      # пауза между итерациями цикла (сек)
# =============================================

if ($Agent) {
    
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
            try {
                $identity = New-Object System.Security.Principal.WindowsIdentity($hToken)
                $result.UserName = $identity.Name
                $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
                $isAdmin = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
                $identity.Dispose()
    
                # если UAC включен, основной токен урезан - проверяем связанный повышенный токен (19 = TokenLinkedToken)
                if (-not $isAdmin) {
                    $hLinkedToken = [IntPtr]::Zero
                    $retLen = 0
                    if ($WTS::GetTokenInformation($hToken, [Win32.WTSApi+TOKEN_INFORMATION_CLASS]::TokenLinkedToken, [ref]$hLinkedToken, [IntPtr]::Size, [ref]$retLen)) {
                        try {
                            $linkedIdentity = New-Object System.Security.Principal.WindowsIdentity($hLinkedToken)
                            $linkedPrincipal = New-Object System.Security.Principal.WindowsPrincipal($linkedIdentity)
                            $isAdmin = $linkedPrincipal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
                            $linkedIdentity.Dispose()
                        }
                        finally {
                            $null = $WTS::CloseHandle($hLinkedToken)
                        }
                    }
                }
                $result.IsAdmin = $isAdmin
            }
            finally {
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
                    } else {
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
            try {
                $Reply = $Ping.Send($TargetIp, 1000, $PingBuffer)
                $PingSuccess = ($Reply.Status -eq [System.Net.NetworkInformation.IPStatus]::Success)
                $PingText = if ($PingSuccess) { "OK ($($Reply.RoundtripTime)ms)" } else { "$($Reply.Status)" }
            }
            catch {
                $PingSuccess = $false
                $PingText = "Error"
            }
            
            if (-not $PingSuccess) {
                $count++
            }
            else {
                $count = 0
            }
            
            if ($count -ge $MaxFailedPings) {
                $count = 0
                
                $Title = "Внимание"
                $Message = "Похоже, недавно использовалось другое устройство (телевизор или смартфон). Продолжить можно будет после перерыва.`r`n`r`nСеанс завершится через $GracePeriodSeconds секунд или при нажатии на кнопку ОК."
                $Response = 0
                
                # MB_TOPMOST | MB_ICONWARNING | MB_OK
                $MsgBoxStyle = 0x00040000 -bor 0x00000030
                
                $null = $WTS::WTSSendMessage([IntPtr]::Zero, $ActiveSessionId, $Title, $Title.Length * 2, $Message, $Message.Length * 2, $MsgBoxStyle, $GracePeriodSeconds, [ref]$Response, $true)
                
                # отключаем сессию сразу после нажатия ОК или истечения таймера
                $null = $WTS::WTSDisconnectSession([IntPtr]::Zero, $ActiveSessionId, $false)
                
                $EventText = " | >>> ОТКЛЮЧЕНИЕ СЕССИИ (Response: $Response) <<<"
            }
        }
        if ($DebugMode) {
            $Time = Get-Date -Format "HH:mm:ss"
            $StatusText = if ($IsNonAdminActive) { "Обычный пользователь (Активен)" } else { "Заблокирован / Админ / Нет сессии" }
            $UserText = if ($CurrentUser) { "$CurrentUser (Admin: $IsAdmin)" } else { "N/A" }
            $LogLine = "[$Time] Session: $ActiveSessionId | State: $SessionState, Flags: $SessionFlags | User: $UserText | Mode: $StatusText | Ping: $PingText | Fails: $count/$MaxFailedPings$EventText"
            
            Write-Host $LogLine -ForegroundColor Cyan
            $LogLine | Out-File $DebugLog -Append -Encoding UTF8
        }
        
        Start-Sleep -Seconds $CheckIntervalSeconds
    }
}
else {
    # режим обслуживания: выбор между установкой и удалением
    try {
        if ([string]::IsNullOrEmpty($PSCommandPath)) {
            throw "Не удалось определить путь к файлу. Запустите скрипт как .ps1 файл, а не выделенным фрагментом."
        }
        
        $TaskName = "QwertyK agent"
        $TargetDir = Join-Path -Path $env:ProgramData -ChildPath "Scripts"
        $TargetPath = Join-Path -Path $TargetDir -ChildPath (Split-Path -Path $PSCommandPath -Leaf)
        
        Write-Host "Выберите действие:" -ForegroundColor Cyan
        Write-Host "  [1] Установка (настройка параметров и добавление задания в планировщик)"
        Write-Host "  [2] Удаление (очистка задачи планировщика и удаление файла скрипта из $env:ProgramData)"
        $Mode = Read-Host "Что делаем? (1 или 2)"
        
        if ($Mode -eq '2') {
            #################### ВЕТКА УДАЛЕНИЯ ####################
            Write-Host "Вы действительно хотите удалить $TaskName и очистить файлы (этот файл не пострадает, не переживайте)? (y/N): " -ForegroundColor Red -NoNewline
            $Confirm = Read-Host
            
            if ($Confirm -notmatch '^y$') {
                Write-Host "Удаление отменено." -ForegroundColor Yellow
                Pause
                exit
            }
            
            # удаляем задачу из планировщика
            $Task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
            if ($Task) {
                if ($Task.State -eq 'Running') {
                    Stop-ScheduledTask -TaskName $TaskName -ErrorAction Stop
                    Write-Host "Выполняющаяся задача '$TaskName' остановлена." -ForegroundColor Yellow
                }
                
                Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
                Write-Host "Задача '$TaskName' успешно удалена из планировщика." -ForegroundColor Green
            }
            else {
                Write-Host "Задача '$TaskName' не найдена в планировщике." -ForegroundColor Yellow
            }
            
            # проверяем, не запущен ли скрипт из целевой папки, и удаляем файл
            if ($PSCommandPath -ieq $TargetPath) {
                Write-Host "Внимание: скрипт запущен напрямую из рабочей папки '$TargetDir'." -ForegroundColor Yellow
                Write-Host "Все системные настройки и задачи очищены, но сам файл скрипта останется в папке (вы можете удалить его вручную)." -ForegroundColor Yellow
            }
            elseif (Test-Path -Path $TargetPath) {
                Remove-Item -Path $TargetPath -Force -ErrorAction Stop
                Write-Host "Файл скрипта успешно удален: $TargetPath" -ForegroundColor Green
            }
            else {
                Write-Host "Файл скрипта по пути '$TargetPath' не найден." -ForegroundColor Yellow
            }
            
            Write-Host "Удаление завершено." -ForegroundColor Green
        }
        elseif ($Mode -eq '1') {
            #################### ВЕТКА УСТАНОВКИ ####################
            
            # определяем шлюз по умолчанию
            Write-Host "Определение шлюза..." -ForegroundColor Cyan
            $DefaultGateway = (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue | 
                Sort-Object RouteMetric | 
                Select-Object -First 1).NextHop
            
            $SelectedIp = $null
            if ($DefaultGateway) {
                Write-Host "Обнаружен основной шлюз (роутер): $DefaultGateway" -ForegroundColor Cyan
                if (Test-Connection -ComputerName $DefaultGateway -Count 1 -Quiet -ErrorAction SilentlyContinue) {
                    Write-Host "Шлюз $DefaultGateway успешно отвечает на пинг." -ForegroundColor Green
                    $Confirm = Read-Host "Проверьте адрес, на этом устройстве работает скрипт QwertyK? (Y/n)"
                    if ($Confirm -match '^y?$') {
                        $SelectedIp = $DefaultGateway
                    }
                }
                else {
                    Write-Host "Обнаруженный шлюз $DefaultGateway не отвечает." -ForegroundColor Yellow
                }
            }
            else {
                Write-Host "Не удалось автоматически определить основной шлюз." -ForegroundColor Yellow
            }
            
            # цикл ручного ввода и строгой проверки IP (если шлюз не подошел или от него отказались)
            while (-not $SelectedIp) {
                $InputIp = (Read-Host "Введите IP-адрес роутера").Trim()
                
                # проверяем корректность формата IPv4 (пустой ввод тоже отсеется здесь)
                $ParsedIp = $null
                if (-not ([ipaddress]::TryParse($InputIp, [ref]$ParsedIp)) -or $ParsedIp.AddressFamily -ne 'InterNetwork') {
                    Write-Host "Некорректный или пустой IP-адрес: '$InputIp'." -ForegroundColor Red
                    $Confirm = Read-Host "Попробовать ввести другой адрес? (Y - да / n - прервать установку)"
                    if ($Confirm -notmatch '^y$') {
                        Write-Host "Установка прервана пользователем." -ForegroundColor Yellow
                        Pause
                        exit
                    }
                    continue
                }
                
                # проверяем доступность по пингу
                Write-Host "Проверка доступности $InputIp..." -ForegroundColor Cyan
                if (Test-Connection -ComputerName $InputIp -Count 1 -Quiet -ErrorAction SilentlyContinue) {
                    Write-Host "Адрес $InputIp успешно отвечает" -ForegroundColor Green
                    $SelectedIp = $InputIp
                }
                else {
                    Write-Host "Устройство $InputIp не ответило" -ForegroundColor Yellow
                    $Confirm = Read-Host "Попробовать ввести другой адрес? (Y - да / n - прервать установку)"
                    if ($Confirm -notmatch '^y$') {
                        Write-Host "Установка прервана пользователем." -ForegroundColor Yellow
                        Pause
                        exit
                    }
                }
            }
            
            Write-Host "Текущий файл: $PSCommandPath" -ForegroundColor Cyan
            Write-Host "Целевой путь: $TargetPath" -ForegroundColor Cyan
            $Confirm = Read-Host "Будет создана папка '$TargetDir' (если не существует), файл скрипта будет скопирован в целевую папку и зарегистрирован в планировщике заданий. Продолжить? (Y/n)"
            if ($Confirm -notmatch '^(y|)$') {
                Write-Host "Установка отменена." -ForegroundColor Yellow
                Pause
                exit
            }
            
            # проверяем/создаем папку
            if (-not (Test-Path -Path $TargetDir)) {
                New-Item -Path $TargetDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
                Write-Host "Создана папка: $TargetDir" -ForegroundColor Green
            }
            # если папка уже была - проверяем наличие файла в ней
            elseif (Test-Path -Path $TargetPath) {
                # файл существует: ищем задачу и останавливаем, если она запущена
                $ExistingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
                if ($ExistingTask -and $ExistingTask.State -eq 'Running') {
                    Stop-ScheduledTask -TaskName $TaskName -ErrorAction Stop
                    Write-Host "Выполняющаяся задача '$TaskName' остановлена перед обновлением." -ForegroundColor Yellow
                }
            }
            
            # копируем файл (если он запускается не из целевой папки)
            if ($PSCommandPath -ne $TargetPath) {
                Copy-Item -Path $PSCommandPath -Destination $TargetPath -Force -ErrorAction Stop
                Write-Host "Файл скрипта скопирован в: $TargetPath" -ForegroundColor Green
            }
            
            $Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$TargetPath`" -Agent -TargetIp `"$SelectedIp`""
            
            $Action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $Arguments
            $Trigger = New-ScheduledTaskTrigger -AtLogOn
            $Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
            # для обратной совместимости на старых версиях винды, флажок Остановить задачу, выполняемую дольше Х
            $Settings.ExecutionTimeLimit = "PT0S"
            
            Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Settings $Settings -User "NT AUTHORITY\SYSTEM" -RunLevel Highest -Force -ErrorAction Stop | Out-Null
            Write-Host "Задача '$TaskName' успешно создана." -ForegroundColor Green
            
            # настройка прав доступа (ACL) на сам файл скрипта по новому пути
            $acl = Get-Acl -Path $TargetPath -ErrorAction Stop
            $acl.SetAccessRuleProtection($true, $false)
            
            $sidSystem = New-Object System.Security.Principal.SecurityIdentifier("S-1-5-18")
            $AdminSid = New-Object System.Security.Principal.SecurityIdentifier("S-1-5-32-544")
            $ruleSystem = New-Object System.Security.AccessControl.FileSystemAccessRule($sidSystem, "FullControl", "Allow")
            $ruleAdmins = New-Object System.Security.AccessControl.FileSystemAccessRule($AdminSid, "FullControl", "Allow")
            
            $acl.AddAccessRule($ruleSystem)
            $acl.AddAccessRule($ruleAdmins)
            
            Set-Acl -Path $TargetPath -AclObject $acl -ErrorAction Stop
            Write-Host "Права доступа к файлу скрипта успешно защищены (доступ только у SYSTEM и группы Администраторы)." -ForegroundColor Green
            
            $Confirm = Read-Host "Запустить задание '$TaskName' прямо сейчас? (Y/n)"
            if ($Confirm -match '^y?$') {
                Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop
                Write-Host "Задание '$TaskName' успешно запущено." -ForegroundColor Green
            }
            
            Write-Host "Установка завершена." -ForegroundColor Green
        }
        else {
            Write-Host "Некорректный выбор. Операция прервана." -ForegroundColor Yellow
        }
    }
    catch {
        Write-Host "Ошибка при выполнении операции!" -ForegroundColor Red
        Write-Host "Подробности: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "Убедитесь, что скрипт запущен от имени Администратора." -ForegroundColor Yellow
    }
    
    Pause
}