######################################################################
# МОДУЛЬ ДАННЫХ И ЛОГИКИ MIKROTIK (mtkactrl.psm1)
# QwertyK v2.0.1
######################################################################

$ScriptId = "24c6d2ba"
$AddressListName = "managed-devices-$($ScriptId)"
$DynAddressListName = "dynamic-block-md-$($ScriptId)"
$TargetScriptName = "parental-control-$($ScriptId)"

# словарь названий и типов проверки
$SettingsMeta = [ordered]@{
    "parentalControlTrafficStartTime"    = @{ Label = "Время последнего изменения состояния"; ReadOnly = $true }
    "parentalControlSessionUsageTime"    = @{ Label = "Продолжительность текущей сессии";     ReadOnly = $true }
    "parentalControlDailyUsageTime"      = @{ Label = "Всего использовано времени сегодня";   ReadOnly = $true }
    "dynamic-block-md"                   = @{ Label = "Длительность действующей блокировки";  ReadOnly = $true }

    "parentalControlBonusTime"           = @{ Label = "Бонусное время";                 Type = "Time"; Storage = "Env" }
    "time-allowed-from-$($ScriptId)"     = @{ Label = "Разрешенное время с";            Type = "Time"; Storage = "Dns" }
    "time-allowed-until-$($ScriptId)"    = @{ Label = "Разрешенное время до";           Type = "Time"; Storage = "Dns" }
    "time-daily-limit-$($ScriptId)"      = @{ Label = "Дневной лимит времени";          Type = "Time"; Storage = "Dns" }
    "time-session-limit-$($ScriptId)"    = @{ Label = "Лимит одной сессии";             Type = "Time"; Storage = "Dns" }
    "time-cooldown-$($ScriptId)"         = @{ Label = "Перерыв после сессии";           Type = "Time"; Storage = "Dns" }
    "idle-packet-threshold-$($ScriptId)" = @{ Label = "Порог пакетов активности";       Type = "Int";  Storage = "Dns" }
    "auto-make-dhcp-static-$($ScriptId)" = @{ Label = "Авто-закрепление DHCP (Static)"; Type = "Bool"; Storage = "Dns"; DisplayMap = @{ "true" = "да"; "false" = "нет" } }
}

#####################################################################
# ПОДКЛЮЧЕНИЕ И ПРОВЕРКА ЗАВИСИМОСТЕЙ
#####################################################################
function Connect-MikrotikSession {
    param (
        $Session,
        [string]$TargetIp = $null,
        [string]$CredFilePath = $null
    )

    # безопасная проверка: если $Session -eq $null, вторая часть не вычисляется
    if ($null -ne $Session -and $Session.Connected) {
        return $Session
    }

    # проверка наличия и при необходимости установка NuGet / Posh-SSH
    if (-not (Get-Module -ListAvailable -Name Posh-SSH)) {
        if (-not (Confirm-Action -Title "Модуль Posh-SSH не установлен" -Message "Установить модуль Posh-SSH из PowerShell Gallery сейчас?" -DefaultYes)) {
            return $null
        }

        try {
            Write-Host "Установка модуля Posh-SSH..." -ForegroundColor Yellow

            # добавляем TLS 1.2 перед обращением к PowerShell Gallery, только если не используется SystemDefault (это для старых сборок винды)
            if ([Net.ServicePointManager]::SecurityProtocol -ne [Net.SecurityProtocolType]::SystemDefault) {
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
            }

            if (-not (Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue)) {
                Write-Host "Провайдер NuGet не найден. Устанавливаем..." -ForegroundColor Yellow
                $null = Install-PackageProvider -Name NuGet -Force -Scope CurrentUser -ErrorAction Stop
            }
            $null = Install-Module -Name Posh-SSH -Force -AllowClobber -Scope CurrentUser -ErrorAction Stop
        }
        catch {
            Write-Host "Не удалось установить модуль Posh-SSH: $($_.Exception.Message)" -ForegroundColor Red
            $null = Read-Host "Нажмите Enter для возврата"
            return $null
        }
    }

    # подключаем модуль (если он еще не загружен в текущую сессию)
    if (-not (Get-Module -Name Posh-SSH)) {
        try {
            Import-Module Posh-SSH -ErrorAction Stop
        }
        catch {
            Write-Host "Не удалось загрузить модуль Posh-SSH: $($_.Exception.Message)" -ForegroundColor Red
            $null = Read-Host "Нажмите Enter для возврата"
            return $null
        }
    }

    # запрос IP роутера (если не передан напрямую)
    $SelectedIp = if ($TargetIp) {
        Write-Host "Попытка подключения к $TargetIp..." -ForegroundColor Yellow
        Write-Host ""
        $TargetIp
    } else {
        Write-Host "Для выполнения этой команды необходимо подключение к MikroTik" -ForegroundColor Yellow
        Write-Host ""
        Get-RouterIpAddress
    }

    if (-not $SelectedIp) {
        return $null
    }

    $LastUser = "admin"
    $SavedCred = $null

    # ищем файл на диске ОДИН раз и запоминаем состояние
    $CredFile = if ($CredFilePath -and (Test-Path -Path $CredFilePath)) {
        Get-Item -Path $CredFilePath -ErrorAction SilentlyContinue
    } else {
        $CredPattern = Join-Path $env:LOCALAPPDATA "QwertyK_MikroTik_${SelectedIp}_*.xml"
        Get-ChildItem -Path $CredPattern -File -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    $HasSavedCredFile = [bool]$CredFile

    if ($HasSavedCredFile) {
        try {
            $SavedCred = Import-Clixml -Path $CredFile.FullName -ErrorAction Stop
        }
        catch {
            Write-Warning "Сохраненный файл учетных данных поврежден или создан на другом ПК. Он будет удален."
            Remove-Item -Path $CredFile.FullName -Force -ErrorAction SilentlyContinue
            # Сбрасываем состояние, так как файл удален
            $CredFile = $null
            $HasSavedCredFile = $false
        }
    }

    while ($true) {
        if ($null -ne $SavedCred) {
            $Cred = $SavedCred
            $SavedCred = $null
        } else {
            Write-Host "Запрос учетных данных"
            try {
                $Cred = Get-Credential -UserName $LastUser -Message "Введите имя пользователя и пароль от MikroTik ($SelectedIp)" -ErrorAction Stop
                if ($null -eq $Cred) {
                    Write-Host "Пользователь отменил ввод учетных данных. Возврат в меню..."
                    Start-Sleep -Milliseconds 1500
                    return $null
                }
                # запоминаем введенный логин, чтобы при ошибке пароля не вводить его заново
                $LastUser = $Cred.UserName
            }
            catch {
                Write-Host "Ошибка при запросе учетных данных: $($_.Exception.Message)" -ForegroundColor Red
                $null = Read-Host "Нажмите Enter для возврата"
                return $null
            }
        }

        # попытка подключения по SSH
        try {
            $NewSession = New-SSHSession -ComputerName $SelectedIp -Credential $Cred -AcceptKey -ErrorAction Stop
            $NewSession | Add-Member -NotePropertyName "Credential" -NotePropertyValue $Cred

            # проверяем переменную в памяти вместо обращения к диску
            if (-not $HasSavedCredFile) {
                Write-Host "Можно сохранить пароль, чтобы не вводить его повторно.`nПароль будет зашифрован средствами Windows (DPAPI) и привязан к вашей текущей учетной записи.`nЭто безопасно.`n " -ForegroundColor Yellow
                
                if (Confirm-Action -Title "" -Message "Запомнить учетные данные для $($Cred.UserName)@$SelectedIp на этом ПК?" -DefaultYes) {
                    $InvalidChars = [regex]::Escape(-join [IO.Path]::GetInvalidFileNameChars())
                    $SafeUser = $Cred.UserName -replace "[$InvalidChars]", '_'
                    $NewCredFile = Join-Path $env:LOCALAPPDATA "QwertyK_MikroTik_${SelectedIp}_${SafeUser}.xml"
                    $Cred | Export-Clixml -Path $NewCredFile
                }
            }

            return $NewSession
        }
        catch {
            $ExceptionType = $_.Exception.GetType().FullName

            if ($ExceptionType -eq "Renci.SshNet.Common.SshAuthenticationException") {
                # удаляем сохраненный файл по уже известному пути и обновляем флаг
                if ($HasSavedCredFile) {
                    Remove-Item -Path $CredFile.FullName -Force -ErrorAction SilentlyContinue
                    $CredFile = $null
                    $HasSavedCredFile = $false
                }
                Write-Warning "Ошибка авторизации: неверный логин или пароль. Попробуйте еще раз."
                continue
            }

            Write-Host "Произошла ошибка: $($_.Exception.Message)" -ForegroundColor Red
            switch ($ExceptionType) {
                "System.Net.Sockets.SocketException" {
                    Write-Warning "Ошибка сети: роутер недоступен (неверный IP, нет пинга или выключен SSH)."
                }
                "Renci.SshNet.Common.SshOperationTimeoutException" {
                    Write-Warning "Таймаут: роутер не ответил вовремя."
                }
                "Renci.SshNet.Common.SshConnectionException" {
                    Write-Warning "Ошибка SSH-соединения (например, несовпадение алгоритмов шифрования)."
                }
                default {
                    Write-Error "Неизвестная ошибка ($ExceptionType): $($_.Exception.Message)"
                }
            }

            $null = Read-Host "Нажмите Enter для возврата"
            return $null
        }
    }

}

function Get-SavedMikrotikCredentials {
    $Files = Get-ChildItem -Path $env:LOCALAPPDATA -Filter "QwertyK_MikroTik_*_*.xml" -File -ErrorAction SilentlyContinue

    if (-not $Files) {
        return @(
            [PSCustomObject]@{
                DisplayName = "Нет сохраненных учетных данных"
                Key         = $null
                IsReadOnly  = $true
            }
        )
    }

    foreach ($File in $Files) {
        if ($File.BaseName -match '^QwertyK_MikroTik_([^_]+)_(.+)$') {
            $Ip   = $matches[1]
            $User = $matches[2]
            [PSCustomObject]@{
                DisplayName = "$User@$Ip"
                Key         = $File.FullName
                IsReadOnly  = $false
            }

        }
    }
}

function Remove-SavedMikrotikCredential {
    param (
        [Parameter(Mandatory)]
        [string]$Key
    )

    if (Test-Path -Path $Key) {
        Remove-Item -Path $Key -Force -ErrorAction SilentlyContinue
    }

    return $true
}

function Invoke-MikrotikSSHCommand {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory, Position = 0)]
        [int[]]$SessionId,

        [Parameter(Mandatory, Position = 1)]
        [string]$Command,

        [int]$TimeOut = 10,

        [switch]$ExpectEmptyOutput
    )

    # достаем переданный -ErrorAction (если не передан — берем глобальный $ErrorActionPreference)
    $CallerErrorAction = if ($PSBoundParameters.ContainsKey('ErrorAction')) {
        [string]$PSBoundParameters['ErrorAction']
    } else {
        [string]$ErrorActionPreference
    }

    $SSHError  = $null
    $Result    = $null
    $ErrRecord = $null

    # ловим и нетерминирующие ошибки через -ErrorVariable, и терминирующие через try/catch
    try {
        $Result = Invoke-SSHCommand -SessionId $SessionId -Command $Command -TimeOut $TimeOut -ErrorVariable SSHError -ErrorAction SilentlyContinue
        if ($SSHError) {
            $ErrRecord = $SSHError[0]
        }
    }
    catch {
        $ErrRecord = $_
    }

    # если поймали ошибку любым из двух способов
    if ($null -ne $ErrRecord) {
        # если вызывающий код сам ждет исключение (-ErrorAction Stop) — отдаем ошибку ему
        if ($CallerErrorAction -eq 'Stop') { throw $ErrRecord }

        # если вызвали с -ErrorAction SilentlyContinue — молча выходим
        if ($CallerErrorAction -eq 'SilentlyContinue') { return $null }

        # достаем реальное исключение из обертки MethodInvocationException, если оно там есть
        $RealException = if ($null -ne $ErrRecord.Exception.InnerException) { $ErrRecord.Exception.InnerException } else { $ErrRecord.Exception }
        $ExceptionType = $RealException.GetType().FullName

        # во всех остальных случаях — выводим понятное сообщение
        Write-Host ""
        switch ($ExceptionType) {
            "Renci.SshNet.Common.SshConnectionException" {
                Write-Host "Потеряно SSH-соединение с MikroTik: $($RealException.Message)" -ForegroundColor Red
            }
            "Renci.SshNet.Common.SshOperationTimeoutException" {
                Write-Host "Превышено время ожидания ответа от MikroTik (возможно, изменился IP или пропала связь)." -ForegroundColor Red
            }
            "System.Management.Automation.ItemNotFoundException" {
                Write-Host "Активная SSH-сессия не найдена или уже закрыта." -ForegroundColor Red
            }
            default {
                Write-Host "Ошибка при выполнении SSH-команды ($ExceptionType): $($RealException.Message)" -ForegroundColor Red
            }
        }

        $null = Read-Host "Нажмите Enter для продолжения"
        return $null
    }

    $OutText   = if ($null -ne $Result) { ($Result.Output -join '; ').Trim() } else { '' }
    $HasFailed = ($null -ne $Result) -and (
        ($Result.ExitStatus -ne 0) -or
        ($ExpectEmptyOutput -and -not [string]::IsNullOrWhiteSpace($OutText))
    )

    # если команда упала на стороне RouterOS
    if ($HasFailed) {
        if ($CallerErrorAction -eq 'Stop') {
            throw "Ошибка выполнения команды на MikroTik: $OutText"
        }
        if ($CallerErrorAction -notin 'Stop', 'SilentlyContinue') {
            $Msg = if ($OutText) { $OutText } else { "код $($Result.ExitStatus)" }
            Write-Warning "`nКоманда на MikroTik завершилась с ошибкой: $Msg"
            Write-Host "Текст команды:"
            Write-Host "$Command" -ForegroundColor Yellow
            Write-Host ""
            $null = Read-Host "Нажмите Enter для продолжения"
        }
        return $null
    }

    return $Result
}

# проверка и синхронизация часов/часового пояса
function Sync-MikrotikClock {
    param (
        [Parameter(Mandatory)]
        $Session,

        [Parameter(Mandatory)]
        $DeviceInfo,

        [int]$ToleranceSeconds = 120
    )

    Write-Host "`nПроверка настроек времени на MikroTik..."

    # считаем смещение часового пояса компа в секундах и в формате +HH:mm
    $Offset          = [System.TimeZoneInfo]::Local.BaseUtcOffset
    $PcOffsetSeconds = [int]$Offset.TotalSeconds
    $Sign            = if ($PcOffsetSeconds -lt 0) { "-" } else { "+" }
    $PcOffsetStr     = "{0}{1:00}:{2:00}" -f $Sign, [Math]::Abs($Offset.Hours), [Math]::Abs($Offset.Minutes)

    # забираем статус NTP, текущее смещение (в секундах) и время роутера
    $Cmd  = ':put ("ntp=" . [/system ntp client get enabled])'
    $Cmd += '; :put ("gmt-offset=" . [/system clock get gmt-offset])'
    $Cmd += '; :put ("datetime=" . [/system clock get date] . " " . [/system clock get time])'

    $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $Cmd
    if ($null -eq $Result) { return $false }

    $Data = ConvertFrom-KeyValueOutput -Lines $Result.Output

    $IsNtpEnabled = ($Data['ntp'] -eq 'true')
    $RawOffset    = [int64]$Data['gmt-offset']
    if ($RawOffset -gt 0x7FFFFFFF) { $RawOffset -= 0x100000000 }
    $RouterOffsetSeconds = [int]$RawOffset

    # форматируем текущее смещение роутера для понятного вывода пользователю
    $RouterSign      = if ($RouterOffsetSeconds -lt 0) { "-" } else { "+" }
    $RouterTs        = [timespan]::FromSeconds([Math]::Abs($RouterOffsetSeconds))
    $RouterOffsetStr = "{0}{1:00}:{2:00}" -f $RouterSign, $RouterTs.Hours, $RouterTs.Minutes

    # парсим и сверяем время с учетом разницы часовых поясов
    $RouterTimeStr  = $Data['datetime'].Trim()
    $PcNow          = Get-Date
    $RouterDateTime = [datetime]::MinValue
    [string[]]$Formats = @("yyyy-MM-dd HH:mm:ss", "MMM/dd/yyyy HH:mm:ss")
    $Culture        = [System.Globalization.CultureInfo]::InvariantCulture

    if (-not [datetime]::TryParseExact($RouterTimeStr, $Formats, $Culture, [System.Globalization.DateTimeStyles]::None, [ref]$RouterDateTime)) {
        Write-Host "`nНе удалось распознать формат времени с MikroTik: '$RouterTimeStr'." -ForegroundColor Yellow
        return $false
    }

    $FormattedRouterTime = $RouterDateTime.ToString("HH:mm:ss dd.MM.yyyy")
    $FormattedPcTime     = $PcNow.ToString("HH:mm:ss dd.MM.yyyy")
    $OffsetDiffSeconds   = $PcOffsetSeconds - $RouterOffsetSeconds
    $DiffSeconds         = [Math]::Abs(($PcNow - $RouterDateTime.AddSeconds($OffsetDiffSeconds)).TotalSeconds)

    # запоминаем результаты проверок
    $IsTimeOk   = ($DiffSeconds -le $ToleranceSeconds)
    $IsOffsetOk = ($RouterOffsetSeconds -eq $PcOffsetSeconds)

    if ($IsTimeOk) {
        Write-Host "Время на MikroTik корректно ($FormattedRouterTime, GMT: $RouterOffsetStr)." -ForegroundColor Green
    } else {
        Write-Host "`nВремя на MikroTik ($FormattedRouterTime, GMT $RouterOffsetStr) отличается от времени ПК ($FormattedPcTime, GMT: $PcOffsetStr)." -ForegroundColor Yellow
    }

    # если пояс отличается -> предлагаем исправить
    if (-not $IsOffsetOk) {
        Write-Host "Часовой пояс на MikroTik ($RouterOffsetStr) отличается от пояса на этом ПК ($PcOffsetStr)." -ForegroundColor Yellow

        if (Confirm-Action -Title "" -Message "Заменить часовой пояс MikroTik на ${PcOffsetStr}?" -DefaultYes) {
            $cmd = "/system clock set time-zone-autodetect=no time-zone-name=manual; /system clock manual set time-zone=$PcOffsetStr"
            $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $cmd -ExpectEmptyOutput
            if ($null -eq $Result) { return $false }

            $RouterOffsetStr     = $PcOffsetStr
            $RouterOffsetSeconds = $PcOffsetSeconds
            Write-Host "Часовой пояс обновлен на $PcOffsetStr" -ForegroundColor Green
        }
    }

    # если NTP выключен -> предлагаем исправить
    $NeedWait = $false
    if (-not $IsNtpEnabled) {
        Write-Host "На MikroTik не включен NTP-клиент (автосинхронизация времени)." -ForegroundColor Yellow

        if (Confirm-Action -Title "" -Message "Включить NTP-клиент (pool.ntp.org)?" -DefaultYes) {
            $Cmd = if ($DeviceInfo.MajorVersion -eq 7) {
                '/system ntp client set enabled=yes servers=0.pool.ntp.org,1.pool.ntp.org'
            } else {
                '/system ntp client set enabled=yes primary-ntp=[:resolve 0.pool.ntp.org] secondary-ntp=[:resolve 1.pool.ntp.org]'
            }
            $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $Cmd -ExpectEmptyOutput
            if ($null -eq $Result) { return $false }

            $IsNtpEnabled = $true
            $NeedWait     = $true
            Write-Host "NTP-клиент включен." -ForegroundColor Green
        }
    }

    # если время изначально было корректным -> выходим успешно независимо от ответов
    if ($IsTimeOk) { return $true }

    # если время сбито, а NTP так и не включен -> уточним еще раз
    if (-not $IsNtpEnabled) {
        Write-Warning "Для корректной работы расписаний требуется точное время на MikroTik."
        return (Confirm-Action -Title "" -Message "Вы действительно хотите продолжить установку без настройки времени?")
    }

    # ждем синхронизации и перепроверяем время после включения/перезапуска NTP
    while ($true) {
        if ($NeedWait) {
            Write-Host "Ожидание синхронизации времени по сети..." -ForegroundColor DarkGray
            Start-Sleep -Seconds 3
        }

        $Cmd = ':put ([/system clock get date] . " " . [/system clock get time])'
        $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $Cmd
        if ($null -eq $Result) { return $false }

        $RouterTimeStr = ($Result.Output -join "").Trim()
        $PcNow         = Get-Date

        if ([datetime]::TryParseExact($RouterTimeStr, $Formats, $Culture, [System.Globalization.DateTimeStyles]::None, [ref]$RouterDateTime)) {
            $FormattedRouterTime = $RouterDateTime.ToString("HH:mm:ss dd.MM.yyyy")
            $FormattedPcTime     = $PcNow.ToString("HH:mm:ss dd.MM.yyyy")
            $OffsetDiffSeconds   = $PcOffsetSeconds - $RouterOffsetSeconds
            $DiffSeconds         = [Math]::Abs(($PcNow - $RouterDateTime.AddSeconds($OffsetDiffSeconds)).TotalSeconds)

            if ($DiffSeconds -le $ToleranceSeconds) {
                Write-Host "Время на MikroTik корректно ($FormattedRouterTime, GMT: $RouterOffsetStr)." -ForegroundColor Green
                return $true
            }

            Write-Host "`nВремя на MikroTik ($FormattedRouterTime, GMT $RouterOffsetStr) отличается от времени ПК ($FormattedPcTime, GMT: $PcOffsetStr)." -ForegroundColor Yellow
        } else {
            Write-Host "`nНе удалось распознать формат времени с MikroTik: '$RouterTimeStr'." -ForegroundColor Yellow
            return $false
        }

        if (-not (Confirm-Action -Title "Часы не синхронизированы. Иногда синхронизация может занять несколько секунд." -Message "Проверить повторно?" -DefaultYes)) {
            return $false
        }

        # принудительно перезапускаем NTP клиент, чтобы роутер сразу выполнил запрос на сервер, не дожидаясь таймера
        $cmd = "/system ntp client set enabled=no; /system ntp client set enabled=yes"
        $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $cmd -ExpectEmptyOutput
        if ($null -eq $Result) { return $false }

        $NeedWait = $true
    }
}

#####################################################################
# УСТАНОВКА И УДАЛЕНИЕ
#####################################################################

# установка скрипта на микротик
function Install-MikrotikScript {
    param (
        [Parameter(Mandatory)]
        $Session,

        [Parameter(Mandatory)]
        $DeviceInfo,

        [string]$SourceScriptPath = (Join-Path $PSScriptRoot "mtkagent.rsc")
    )

    $RscFileName = "mtkagent-deploy.rsc"
    if (-not (Test-Path -Path $SourceScriptPath)) {
        throw "Не найден исходный файл скрипта: $SourceScriptPath"
    }

    # проверяем и синхронизируем часы перед установкой
    if (-not (Sync-MikrotikClock -Session $Session -DeviceInfo $DeviceInfo)) {
        return $false
    }

    Write-Host "`nУстановка скрипта..."

    $LocalTempPath    = Join-Path ([System.IO.Path]::GetTempPath()) $RscFileName
    $RawCode    = [System.IO.File]::ReadAllText($SourceScriptPath, [System.Text.Encoding]::UTF8)

    # TODO предоставить интерактивный выбор бриджа, если их больше одного, а также ввод адресов устройств на этапе установки
    # перед этим нужно будет запросить список бриджей с устройства
    #$EnvPrefix = ':global parentalControlInitBridgeName "{0}"; :global parentalControlInitDevices {1}; ' -f $BridgeName, $RouterOsIpArray

    $RscContent = '/system script remove [find name="{0}"]'
    $RscContent += '; /system script add name="{0}" policy=read,write,policy,test source={{ {1} }}'
    # запуск с параметром в глобалке, чтобы очистить артефакты
    $RscContent += '; :global parentalControlUninstall true; /system script run "{0}"'
    # к этому моменту глобалки уже нет, повторный запуск без нее - чистая установка
    $RscContent += '; /system script run "{0}"'
    $RscContent = $RscContent -f $TargetScriptName, $RawCode

    $Win1251 = [System.Text.Encoding]::GetEncoding(1251)
    [System.IO.File]::WriteAllText($LocalTempPath, $RscContent, $Win1251)

    $SftpSession = $null
    try {
        $SftpSession = New-SFTPSession -ComputerName $Session.Host -Credential $Session.Credential -AcceptKey -ErrorAction Stop
        Set-SFTPItem -SessionId $SftpSession.SessionId -Path $LocalTempPath -Destination "/" -Force -ErrorAction Stop

        $ImportResult = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command "/import $RscFileName"
        if ($null -eq $ImportResult) { return $false }
    }
    finally {
        if ($null -ne $SftpSession) {
            $null = Remove-SFTPSession -SessionId $SftpSession.SessionId -ErrorAction SilentlyContinue
        }
        $cmd = '/file remove [find name="{0}"]' -f $RscFileName
        $null = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $cmd -ErrorAction SilentlyContinue
        Remove-Item -Path $LocalTempPath -Force -ErrorAction SilentlyContinue
    }
    
    return $true
}

# удаление скрипта и артефактов с микротик
function Uninstall-MikrotikScript {
    param (
        [Parameter(Mandatory)]
        $Session
    )

    $cmd = ':global parentalControlUninstall true; /system script run "{0}"; /system script remove "{0}"' -f $TargetScriptName

    $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $cmd -ExpectEmptyOutput
    return ($null -ne $Result)

}

function ConvertElapsedToEventTime {
    param (
        [string]$DiffTimeStr
    )

    if ([string]::IsNullOrWhiteSpace($DiffTimeStr)) {
        return $null
    }

    $cleanOutput = $DiffTimeStr.Trim()

    if ($cleanOutput -match '^(?:(\d+)w)?(?:(\d+)d)?(\d{2}:\d{2}:\d{2})$') {
        $weeks = if ($matches[1]) { [int]$matches[1] } else { 0 }
        $days  = if ($matches[2]) { [int]$matches[2] } else { 0 }
        $totalDays = ($weeks * 7) + $days

        $now = Get-Date
        $diff = [timespan]::Parse("$totalDays.$($matches[3])")
        $eventTime = $now - $diff

        if ($eventTime.Date -eq $now.Date) {
            return $eventTime.ToString('HH:mm:ss')
        }

        return $eventTime.ToString('HH:mm:ss dd.MM.yyyy')
    }

    return $null
}

#####################################################################
# ЧТЕНИЕ И ЗАПИСЬ ДАННЫХ
#####################################################################

# парсинг вывода ssh-команд формата "ключ=значение" в хеш-таблицу
function ConvertFrom-KeyValueOutput {
    param (
        [string[]]$Lines
    )

    $KvMap = @{}
    foreach ($Line in $Lines) {
        if ($Line -match '^([^=]+)=(.*)$') {
            $KvMap[$matches[1].Trim()] = $matches[2].Trim()
        }
    }
    return $KvMap
}

# получение информации об устройстве MikroTik
function Get-MikrotikDeviceInfo {
    param (
        [Parameter(Mandatory)]
        $Session
    )

    # забираем модель, версию и имя роутера за один проход в формате ключ=значение
    $cmd  = ':put ("board=" . [/system resource get board-name])'
    $cmd += '; :put ("version=" . [/system resource get version])'
    $cmd += '; :put ("identity=" . [/system identity get name])'

    $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $cmd
    if ($null -eq $Result) { return $null }

    # сначала парсим вывод во временный словарь
    $Data = ConvertFrom-KeyValueOutput -Lines $Result.Output

    # вытаскиваем мажорную версию (6, 7 и т.д.), чтобы потом не парсить строку каждый раз
    $MajorVer = if ($Data['version'] -match '^(\d+)\.') { [int]$matches[1] } else { 0 }

    return [PSCustomObject]@{
        BoardName    = $Data['board']
        Identity     = $Data['identity']
        Version      = $Data['version']
        MajorVersion = $MajorVer
    }
}

# получение параметров времени и общих настроек
function Get-MikrotikSettings {
    param (
        [Parameter(Mandatory)]
        $Session
    )

    # собираем и выводим в формате "ключ=значение":
    # статичные параметры из отключенных DNS-записей (с суффиксом $ScriptId),
    $cmd = ':foreach i in=[/ip dns static find name~"{0}\$" disabled=yes] do={{:put ([/ip dns static get $i name] . "=" . [/ip dns static get $i text])}}' -f $script:ScriptId
    # активные глобальные переменные "parentalControl*"
    $cmd += '; :local startTime 0s'
    $cmd += '; :foreach i in=[/system script environment find name~"^parentalControl"] do={'
    $cmd += '      :local r [/system script environment get $i]'
    $cmd += ';     :if ($r->"name" = "parentalControlTrafficStartTime") do={'
    $cmd += '          :set startTime ($r->"value")'
    $cmd += '      }'
    $cmd += ';     :put ($r->"name" . "=" . $r->"value")'
    $cmd += '  }'
    # прошедшее время с начала последней сессии (diffTime = uptime - parentalControlTrafficStartTime)
    $cmd += '; :put ("diffTime=" . ([/system resource get uptime] - $startTime))'
    # таймаут из динамического адресного листа
    $cmd += '; :local firstDynItem ([/ip firewall address-list find list="{0}"]->0)' -f $DynAddressListName
    $cmd += '; :if ([:len $firstDynItem] > 0) do={'
    $cmd += '      :put ("dynamic-block-md" . "=" . [/ip firewall address-list get $firstDynItem timeout])'
    $cmd += '  } else={'
    $cmd += '      :put ("dynamic-block-md" . "=" . "00:00:00")'
    $cmd += '}'
    $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $cmd
    if ($null -eq $Result) { return $null }

    # сначала парсим вывод во временный словарь
    $Data = ConvertFrom-KeyValueOutput -Lines $Result.Output

    # переводим uptime старта сессии в реальное время ПК
    if ($Data.ContainsKey('parentalControlTrafficStartTime') -and $Data.ContainsKey('diffTime')) {
        $Data['parentalControlTrafficStartTime'] = ConvertElapsedToEventTime -DiffTimeStr $Data['diffTime']
    }

    # собираем итоговый массив в порядке ключей из $SettingsMeta
    $Items = @(
        foreach ($Key in $SettingsMeta.Keys) {
            # если переменной нет на роутере - пропускаем (сохраняем прежнее поведение)
            if (-not $Data.ContainsKey($Key)) { continue }

            $Meta       = $SettingsMeta[$Key]
            $IsReadOnly = [bool]$Meta.ReadOnly

            $RawVal     = $Data[$Key]
            $DisplayVal = if ($Meta.DisplayMap -and $Meta.DisplayMap.ContainsKey($RawVal)) {
                $Meta.DisplayMap[$RawVal]
            } else {
                $RawVal
            }

            [PSCustomObject]@{
                DisplayName  = $Meta.Label
                Key          = $Key
                Value        = $Data[$Key]
                DisplayValue = $DisplayVal
                IsReadOnly   = $IsReadOnly
                InputType    = $Meta.Type
            }
        }
    )

    return $Items
}


# универсальная функция записи значения настройки в микротик
function Set-MikrotikParam {
    param (
        [Parameter(Mandatory)]
        $Session,
        [Parameter(Mandatory)]
        [string]$Key,
        [Parameter(Mandatory)]
        [string]$Value
    )

    $Meta = $SettingsMeta[$Key]
    if (-not $Meta) {
        Write-Warning "Неизвестный параметр: $Key"
        return $false
    }

    # TODO для строковых значений ($Value), если они появятся, нужно будет делать экранирование кавычек и прочих символов
    if ($Meta.Type -eq "String") {
        Write-Warning "Строковые параметры пока не поддерживаются."
        return $false
    }

    $Cmd = switch ($Meta.Storage) {
        "Dns" { '/ip dns static set [find name="{0}"] text="{1}"' -f $Key, $Value }
        "Env" { ':global {0} {1}; :log info "Parental control: {0} set to {1}"' -f $Key, $Value }
    }

    $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $Cmd -ExpectEmptyOutput
    return ($null -ne $Result)
}


# работа со списком управляемых устройств
function Get-MikrotikManagedDevices {
    param (
        [Parameter(Mandatory)]
        $Session
    )

    $cmd = ':foreach i in=[/ip firewall address-list find list="{0}"] do={{:put ([/ip firewall address-list get $i list] . "=" . [/ip firewall address-list get $i address])}}' -f $script:AddressListName
    $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $cmd
    
    if ($null -eq $Result) { return $null }

    # первый пункт - добавление нового устройства (Key = $null)
    $Items = @(
        [PSCustomObject]@{
            DisplayName  = "Добавить устройство"
            DisplayValue = $null
            Key          = $null
            Value        = $null
            IsReadOnly   = $false
            InputType    = "Ip"
        }
    )

    $Items += foreach ($Line in $Result.Output) {
        if ($Line -match '^([^=]+)=(.*)$') {
            $TrimmedLine = $Line.Trim()
            $Val         = $matches[2].Trim()

            [PSCustomObject]@{
                DisplayName  = $Val
                DisplayValue = $Val
                Key          = $TrimmedLine
                Value        = $Val
                IsReadOnly   = $false
                InputType    = "Ip"
            }
        }
    }

    return $Items
}

function Add-MikrotikManagedDevice {
    param (
        [Parameter(Mandatory)]
        $Session,
        [Parameter(Mandatory)]
        [string]$Value
    )

    $Cmd = '/ip firewall address-list add list="{0}" address={1}' -f $AddressListName, $Value

    $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $Cmd -ExpectEmptyOutput
    return ($null -ne $Result)
}

function Set-MikrotikManagedDevice {
    param (
        [Parameter(Mandatory)]
        $Session,
        [Parameter(Mandatory)]
        [string]$Key,
        [Parameter(Mandatory)]
        [string]$Value
    )

    $ListName, $OldIp = $Key -split '=', 2
    $Cmd = '/ip firewall address-list set [find list="{0}" address={1}] address={2}' -f $ListName, $OldIp, $Value

    $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $Cmd -ExpectEmptyOutput
    return ($null -ne $Result)
}

function Remove-MikrotikManagedDevice {
    param (
        [Parameter(Mandatory)]
        $Session,
        [Parameter(Mandatory)]
        [string]$Key
    )

    $ListName, $OldIp = $Key -split '=', 2
    $Cmd = '/ip firewall address-list remove [find list="{0}" address={1}]' -f $ListName, $OldIp

    $Result = Invoke-MikrotikSSHCommand -SessionId $Session.SessionId -Command $Cmd -ExpectEmptyOutput
    return ($null -ne $Result)
}
