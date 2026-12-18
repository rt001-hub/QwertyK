######################################################################
# МОДУЛЬ ДОПОЛНИТЕЛЬНЫХ ФУНКЦИЙ (tuiutils.psm1)
# QwertyK v2.0
######################################################################

function Show-TuiHeader {
    param (
        [string]$Title,
        [string]$Badge = $null
    )

    Clear-Host
    Write-Host "================================================================================" -ForegroundColor DarkGray
    Write-Host " QwertyK: $Title $Badge" -ForegroundColor White
    Write-Host "================================================================================" -ForegroundColor DarkGray
    Write-Host ""
}

function Read-FormattedInput {
    param (
        [Parameter(Mandatory)]
        [string]$Prompt,
        [Parameter(Mandatory)]
        [ValidateSet('Ip', 'Time', 'Duration', 'Int', 'Bool')]
        [string]$Type,
        [string]$DefaultValue = ""
    )

    Write-Host "$Prompt : " -NoNewline
    $StartLeft = [Console]::CursorLeft
    $StartTop  = [Console]::CursorTop

    # ветка для булевых значений (тумблер)
    if ($Type -eq 'Bool') {
        $State = ($DefaultValue -eq 'true')
        [Console]::CursorVisible = $false

        try {
            while ($true) {
                [Console]::SetCursorPosition($StartLeft, $StartTop)
                if ($State) {
                    Write-Host " [ да ] " -BackgroundColor Green -ForegroundColor Black -NoNewline
                    Write-Host "   нет   " -ForegroundColor DarkGray -NoNewline
                } else {
                    Write-Host "   да   " -ForegroundColor DarkGray -NoNewline
                    Write-Host " [ нет ] " -BackgroundColor Red -ForegroundColor White -NoNewline
                }

                $KeyInfo = [Console]::ReadKey($true)
                switch ($KeyInfo.Key) {
                    { $_ -in 'LeftArrow', 'RightArrow', 'Spacebar' } { $State = -not $State }
                    'Enter' { Write-Host ""; return $(if ($State) { "true" } else { "false" }) }
                    'Escape' { Write-Host ""; return $null }
                    default {
                        if ($KeyInfo.KeyChar -match '[tTyY1]') { $State = $true }
                        elseif ($KeyInfo.KeyChar -match '[fFnN0]') { $State = $false }
                    }
                }
            }
        }
        finally {
            [Console]::CursorVisible = $true
        }
    }

    # ветка для секционных и числовых типов
    $Config = switch ($Type) {
        'Ip' {
            @{
                Sep      = '.'
                Sections = @( @{ Min=1; Max=3; MaxVal=255; Pad=' '; LeadZero=$false } ) * 4
            }
        }
        'Time' {
            @{
                Sep      = ':'
                Sections = @(
                    @{ Min=2; Max=2; MaxVal=23; Pad='_'; LeadZero=$true },
                    @{ Min=2; Max=2; MaxVal=59; Pad='_'; LeadZero=$true },
                    @{ Min=2; Max=2; MaxVal=59; Pad='_'; LeadZero=$true }
                )
            }
        }
        'Duration' {
            @{
                Sep      = ':'
                Sections = @(
                    @{ Min=1; Max=3; MaxVal=999; Pad='_'; LeadZero=$true },
                    @{ Min=2; Max=2; MaxVal=59;  Pad='_'; LeadZero=$true },
                    @{ Min=2; Max=2; MaxVal=59;  Pad='_'; LeadZero=$true }
                )
            }
        }
        'Int' {
            @{
                Sep      = ''
                Sections = ,@{ Min=1; Max=4; MaxVal=[int]::MaxValue; Pad=' '; LeadZero=$false }
            }
        }
    }

    $Count   = $Config.Sections.Count
    $Sep     = $Config.Sep
    $Values  = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $Count; $i++) { $Values.Add("") }
    $Current          = 0

    $Overwrite = $false

    if ($DefaultValue) {
        if ($Sep -ne '') {
            $Parts = $DefaultValue -split [regex]::Escape($Sep)
        } else {
            $Parts = @($DefaultValue)
        }

        if ($Parts.Count -eq $Count) {
            for ($i = 0; $i -lt $Count; $i++) {
                $Sec = $Config.Sections[$i]
                $Val = [string]$Parts[$i]
                $NoBadZero = $Sec.LeadZero -or ($Val.Length -le 1) -or -not $Val.StartsWith('0')

                if ($Val -match '^\d+$' -and $Val.Length -ge $Sec.Min -and $Val.Length -le $Sec.Max -and [long]$Val -le $Sec.MaxVal -and $NoBadZero) {
                    $Values[$i] = $Val
                } else {
                    for ($j = 0; $j -lt $Count; $j++) { $Values[$j] = "" }
                    break
                }
            }
            if ($Values[0]) {
                $Current   = 0
                $Overwrite = $true
            }
        }
    }
    
    while ($true) {
        [Console]::SetCursorPosition($StartLeft, $StartTop)
        
        $Rendered = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt $Count; $i++) {
            $Sec = $Config.Sections[$i]
            $Rendered.Add($Values[$i].PadRight($Sec.Max, $Sec.Pad))
        }
        $Display = [string]::Join($Sep, $Rendered)
        Write-Host "[$Display]" -ForegroundColor Cyan -NoNewline

        $Offset = 1
        for ($i = 0; $i -lt $Current; $i++) {
            $Offset += $Config.Sections[$i].Max + $Sep.Length
        }
        $CurMax = $Config.Sections[$Current].Max
        if (-not $Overwrite) {
            $Offset += [Math]::Min($Values[$Current].Length, $CurMax - 1)
        }
        [Console]::SetCursorPosition($StartLeft + $Offset, $StartTop)

        $KeyInfo = [Console]::ReadKey($true)

        switch ($KeyInfo.Key) {
            'Enter' {
                if ((0..($Count - 1) | Where-Object { $Values[$_].Length -lt $Config.Sections[$_].Min }).Count -eq 0) {
                    Write-Host ""
                    return [string]::Join($Sep, $Values)
                }
            }
            'Escape' {
                Write-Host ""
                return $null
            }
            'Delete' {
                $Values[$Current] = ""
                $Overwrite        = $false
            }
            'Backspace' {
                $Overwrite = $false
                if (-not $Values[$Current] -and $Current -gt 0) { $Current-- }
                if ($Values[$Current]) {
                    $Values[$Current] = $Values[$Current].Remove($Values[$Current].Length - 1)
                }
            }
            'LeftArrow' {
                if ($Current -gt 0) {
                    $Current--
                    $Overwrite = ($Values[$Current].Length -gt 0)
                }
            }
            { $_ -in 'RightArrow', 'Spacebar', 'Tab' -or ($Sep -ne '' -and $KeyInfo.KeyChar -eq $Sep) } {
                if ($Current -lt ($Count - 1) -and $Values[$Current].Length -ge $Config.Sections[$Current].Min) {
                    $Current++
                    $Overwrite = ($Values[$Current].Length -gt 0)
                }
            }
            default {
                $Char = $KeyInfo.KeyChar
                $Sec  = $Config.Sections[$Current]

                if ($Char -match '[0-9]' -and ($Overwrite -or $Values[$Current].Length -lt $Sec.Max)) {
                    $Base      = if ($Overwrite) { "" } else { $Values[$Current] }
                    $Candidate = $Base + $Char
                    $NoBadZero = $Sec.LeadZero -or ($Base -ne '0')

                    if ([long]$Candidate -le $Sec.MaxVal -and $NoBadZero) {
                        $Values[$Current] = $Candidate
                        $Overwrite        = $false
                        if ($Values[$Current].Length -eq $Sec.Max -and $Current -lt ($Count - 1)) {
                            $Current++
                            $Overwrite = ($Values[$Current].Length -gt 0)
                        }
                    }
                }
            }
        }
    }
}

function Confirm-Action {
    param (
        [Parameter(Mandatory)]
        [string]$Message,
        [string]$Title = "Подтверждение",
        [switch]$DefaultYes
    )

    $Yes = New-Object System.Management.Automation.Host.ChoiceDescription "&Yes", "Подтвердить действие"
    $No  = New-Object System.Management.Automation.Host.ChoiceDescription "&No", "Отменить действие"
    $Options = [System.Management.Automation.Host.ChoiceDescription[]]($Yes, $No)
    
    # 0 = Yes по умолчанию, 1 = No по умолчанию
    $DefaultChoice = if ($DefaultYes) { 0 } else { 1 }

    $Result = $Host.UI.PromptForChoice($Title, $Message, $Options, $DefaultChoice)

    return ($Result -eq 0)
}

function Get-RouterIpAddress {
    param (
        [string]$SelectedIp
    )

    $CheckGateway = $true

    # если адрес уже передан и подтвержден в меню
    if ($SelectedIp) {
        Write-Host "Проверка доступности $SelectedIp..."
        if (Test-Connection -ComputerName $SelectedIp -Count 1 -Quiet -ErrorAction SilentlyContinue) {
            Write-Host "Адрес $SelectedIp успешно отвечает."
            return $SelectedIp
        } else {
            Write-Host "Адрес $SelectedIp не отвечает." -ForegroundColor Yellow
            $SelectedIp = $null
            $CheckGateway = Confirm-Action -Title "Не удалось подключиться к указанному адресу." -Message "Попытаться определить шлюз по умолчанию?" -DefaultYes
        }
    }

    # стандартный путь: определяем шлюз по умолчанию
    if ($CheckGateway) {
        $DefaultGateway = (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue | 
            Sort-Object RouteMetric | 
            Select-Object -First 1).NextHop
        
        if ($DefaultGateway) {
            Write-Host "В качестве основного шлюза (роутера) указан адрес: $DefaultGateway"
            if (Test-Connection -ComputerName $DefaultGateway -Count 1 -Quiet -ErrorAction SilentlyContinue) {
                if (Confirm-Action -Title "$DefaultGateway успешно отвечает на пинг." -Message "Использовать этот адрес?" -DefaultYes) {
                    $SelectedIp = $DefaultGateway
                }
            } else {
                Write-Host "Основной шлюз $DefaultGateway не отвечает." -ForegroundColor Yellow
            }
        } else {
            Write-Host "Не удалось автоматически определить основной шлюз." -ForegroundColor Yellow
        }
    }

    # цикл ручного ввода и проверки IP (если адрес не подошел или от него отказались)
    while (-not $SelectedIp) {
        $InputIp = Read-FormattedInput -Prompt "Введите IP-адрес роутера (Esc - отмена)" -Type Ip
        if ($null -eq $InputIp) { return $null }

        Write-Host "`nПроверка доступности $InputIp..."
        if (Test-Connection -ComputerName $InputIp -Count 1 -Quiet -ErrorAction SilentlyContinue) {
            Write-Host "`nАдрес $InputIp успешно отвечает"
            $SelectedIp = $InputIp
            break
        }

        if (-not (Confirm-Action -Title "`nУстройство $InputIp не ответило" -Message "Попробовать ввести другой адрес?" -DefaultYes)) {
            Write-Host "`nВыполнение прервано пользователем. Возврат в меню..."
            Start-Sleep -Milliseconds 1500
            return $null
        }
    }

    return $SelectedIp
}
