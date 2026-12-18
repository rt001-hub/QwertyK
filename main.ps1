######################################################################
# ОСНОВНОЙ СКРИПТ ИНТЕРФЕЙСА (main.ps1)
# QwertyK v2.0
######################################################################


# подключаем модули
Import-Module "$PSScriptRoot\tuiutils.psm1" -Force
Import-Module "$PSScriptRoot\mtkactrl.psm1" -Force
Import-Module "$PSScriptRoot\winactrl.psm1" -Force

$script:AgentTargetDir = Join-Path -Path $env:ProgramData -ChildPath "Scripts"
$script:AgentTaskName  = "QwertyK Agent"

# для хранения активной SSH-сессии
$script:Session = $null
$script:MikrotikDeviceInfo = $null

$script:HostBadge = $null

# Posh-SSH поддерживается только начиная с PowerShell 5.0
$script:CanUseSSH = ($PSVersionTable.PSVersion.Major -ge 5)
$script:SshSuffix = if (-not $script:CanUseSSH) { " [недоступно в PS $($PSVersionTable.PSVersion.Major)]" } else { "" }

# обертка для проверки/установки сессии из пунктов меню
function Connect-Mikrotik {
    param (
        [string]$TargetIp = $null,
        [string]$TargetUser = $null,
        [string]$CredFilePath = $null
    )

    if ($TargetIp -and $null -ne $script:Session -and $script:Session.Connected) {
        if ($script:Session.Host -ne $TargetIp -or ($TargetUser -and $script:Session.Credential.UserName -ne $TargetUser)) {
            $null = Remove-SSHSession -SessionId $script:Session.SessionId -ErrorAction SilentlyContinue
            $script:Session = $null
            $script:MikrotikDeviceInfo = $null
            $script:HostBadge = $null
        }
    }

    if ($null -eq $script:Session -or -not $script:Session.Connected) {
        Show-TuiHeader -Title "Подключение к MikroTik" -Badge $script:HostBadge
    }

    $script:Session = Connect-MikrotikSession -Session $script:Session -TargetIp $TargetIp -CredFilePath $CredFilePath

    if ($null -ne $script:Session -and $script:Session.Connected) {
        $DeviceInfo = Get-MikrotikDeviceInfo -Session $script:Session
        
        # если не удалось получить инфу об устройстве (таймаут/ошибка) — не пускаем в меню
        if ($null -eq $DeviceInfo) {
            return $false
        }

        $script:MikrotikDeviceInfo = $DeviceInfo
        $script:HostBadge = "[$($DeviceInfo.BoardName):$($DeviceInfo.Identity) $($script:Session.Credential.UserName)@$($script:Session.Host)]"
        return $true
    }

    return $false
}

######################################################################
# ОТРИСОВКА И ОБРАБОТКА КЛАВИШ
######################################################################


function Show-BootMenu {
    param (
        [string]$Title = "Выберите действие",
        [PSCustomObject[]]$Items, # ожидает объекты со свойствами Text и IsReadOnly
        [int]$InitialIndex = 0
    )

    # защита от выхода за границы массива (например, если удалили последний элемент)
    $SelectedIndex = if ($InitialIndex -ge 0 -and $InitialIndex -lt $Items.Count) {
        $InitialIndex
    } else {
        [Math]::Max(0, $Items.Count - 1)
    }

    # если попали на пустую строку-разделитель, сдвигаем курсор вверх на рабочий пункт
    while ($SelectedIndex -gt 0 -and -not $Items[$SelectedIndex].Text) {
        $SelectedIndex--
    }

    [Console]::CursorVisible = $false

    try {
        while ($true) {
            Show-TuiHeader -Title $Title -Badge $script:HostBadge

            for ($i = 0; $i -lt $Items.Count; $i++) {
                $Item = $Items[$i]
                if ($i -eq $SelectedIndex -and $Item.Text) {
                    # выделенная строка
                    if ($Item.IsReadOnly) {
                        Write-Host "  > $($Item.Text)  " -BackgroundColor DarkGray -ForegroundColor Gray
                    } else {
                        Write-Host "  > $($Item.Text)  " -BackgroundColor White -ForegroundColor Black
                    }
                } else {
                    # обычная строка (ReadOnly отображается тусклее)
                    $Color = if ($Item.IsReadOnly) { "DarkGray" } else { "Gray" }
                    Write-Host "    $($Item.Text)  " -ForegroundColor $Color
                }
            }

            $HasDeletable = @($Items | Where-Object { $_.CanDelete }).Count -gt 0

            Write-Host ""
            Write-Host "Стрелки [Вверх/Вниз] - выбор, [Enter] - подтвердить" -ForegroundColor DarkGray -NoNewline

            if ($HasDeletable) {
                Write-Host ", " -ForegroundColor DarkGray -NoNewline
                Write-Host "[Del] - удалить" -ForegroundColor Yellow -NoNewline
            }

            Write-Host ", [Esc] - назад/выход" -ForegroundColor DarkGray

            $Key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown").VirtualKeyCode

            switch ($Key) {
                38 { # Вверх
                    $SelectedIndex--
                    if ($SelectedIndex -lt 0) { $SelectedIndex = $Items.Count - 1 }
                    if (-not $Items[$SelectedIndex].Text) {
                        $SelectedIndex = ($SelectedIndex - 1 + $Items.Count) % $Items.Count
                    }
                }
                40 { # Вниз
                    $SelectedIndex++
                    if ($SelectedIndex -ge $Items.Count) { $SelectedIndex = 0 }
                    if (-not $Items[$SelectedIndex].Text) {
                        $SelectedIndex = ($SelectedIndex + 1) % $Items.Count
                    }
                }
                13 { # Enter
                    if (-not $Items[$SelectedIndex].IsReadOnly) {
                        return [PSCustomObject]@{ Index = $SelectedIndex; Action = "Enter" }
                    }
                }
                46 { # Del
                    if ($Items[$SelectedIndex].CanDelete) {
                        return [PSCustomObject]@{ Index = $SelectedIndex; Action = "Delete" }
                    }
                }
                27 { # Esc
                    return [PSCustomObject]@{ Index = -1; Action = "Esc" }
                }
            }
        }
    }
    finally {
        [Console]::CursorVisible = $true
    }
}


######################################################################
# УНИВЕРСАЛЬНЫЙ ДВИЖОК МЕНЮ
######################################################################

# вспомогательная функция-конструктор для удобного создания элементов меню
function New-MenuItem {
    param (
        [string]$DisplayName,
        [string]$DisplayValue,
        [string]$Key,
        [string]$Value,
        [string]$InputType,
        [scriptblock]$SetAction = $null,    # если задан: запрашивает новое значение и вызывает запись
        [scriptblock]$ClickAction = $null,  # если задан: просто выполняет действие (переход/скрипт)
        [scriptblock]$DeleteAction = $null  # если задан: позволяет удалить пункт по клавише Del
    )
    [PSCustomObject]@{
        DisplayName  = $DisplayName
        DisplayValue = if ($DisplayValue) { $DisplayValue } else { $Value }
        Key          = $Key
        Value        = $Value
        InputType    = $InputType
        SetAction    = $SetAction
        ClickAction  = $ClickAction
        DeleteAction = $DeleteAction
    }
}


function Invoke-Menu {
    param (
        [string]$Title,
        [scriptblock]$FetchCommand = $null,     # источник данных (функция, возвращающая массив New-MenuItem)
        [PSCustomObject[]]$StaticItems = @(),   # либо готовый статический массив элементов
        [switch]$IsRoot
    )

    $ExitText = if ($IsRoot) { "Выход" } else { "<- Назад" }
    $LastIndex = 0

    while ($true) {
        # получаем актуальный список элементов (либо из FetchCommand, либо из StaticItems)
        if ($FetchCommand) {
            $Fetched = & $FetchCommand
            # если источник вернул $null (ошибка связи), не открываем/закрываем меню
            if ($null -eq $Fetched) { return }
            $CurrentItems = @($Fetched)
        } else {
            $CurrentItems = @($StaticItems)
        }

        # находим максимальную длину названия среди пунктов со значением
        $MaxLabelLen = 0
        foreach ($Item in $CurrentItems) {
            $HasValue = ($Item.DisplayValue -and $Item.DisplayName -ne $Item.DisplayValue)

            if ($HasValue -and $Item.DisplayName.Length -gt $MaxLabelLen) {
                $MaxLabelLen = $Item.DisplayName.Length
            }
        }

        # готовим массив строк для отрисовки
        $RenderList = @(
            foreach ($Item in $CurrentItems) {
                $HasValue = ($Item.DisplayValue -and $Item.DisplayName -ne $Item.DisplayValue)

                $Text = if ($HasValue) {
                    # добиваем название пробелами до максимальной длины
                    "$($Item.DisplayName.PadRight($MaxLabelLen)) : $($Item.DisplayValue)"
                } else {
                    $Item.DisplayName
                }

                # пункт считается ReadOnly, если у него нет никаких действий
                $IsReadOnly = ($null -eq $Item.SetAction) -and ($null -eq $Item.ClickAction) -and ($null -eq $Item.DeleteAction)

                [PSCustomObject]@{
                    Text       = $Text
                    IsReadOnly = $IsReadOnly
                    CanDelete  = ($null -ne $Item.DeleteAction)
                }
            }

            # пустая строка-разделитель перед кнопкой выхода/возврата
            [PSCustomObject]@{ Text = ""; IsReadOnly = $true; CanDelete = $false }

            # добавляем пункт выхода/возврата в конец
            [PSCustomObject]@{ Text = $ExitText; IsReadOnly = $false; CanDelete = $false }
        )
        $BackIndex = $RenderList.Count - 1

        # отрисовываем меню и передаем сохраненный индекс в функцию
        $Result = Show-BootMenu -Title $Title -Items $RenderList -InitialIndex $LastIndex

        # обновляем позицию выбранного пункта меню перед обработкой действия
        if ($Result.Index -ge 0) {
            $LastIndex = $Result.Index
        }

        # обработка Esc или пункта Назад/Выход
        if ($Result.Action -eq "Esc" -or $Result.Index -eq $BackIndex) {
            return
        }

        $Selected = $CurrentItems[$Result.Index]

        # вариант 0: нажата клавиша Del -> удаляем элемент
        if ($Result.Action -eq "Delete" -and $null -ne $Selected.DeleteAction) {
            Clear-Host
            Write-Host "Удаление элемента:" -ForegroundColor Yellow
            Write-Host "  $($Selected.DisplayName)" -ForegroundColor White
            if ($Selected.Key) { Write-Host "  Ключ: $($Selected.Key)" -ForegroundColor DarkGray }

            if (Confirm-Action -Title "Удаление элемента" -Message "Вы действительно хотите удалить этот элемент?") {
                if (& $Selected.DeleteAction $Selected.Key) {
                    Write-Host "Элемент удален!" -ForegroundColor Green
                    $LastIndex = [Math]::Max(0, $LastIndex - 1)
                    Start-Sleep -Milliseconds 1500
                }
            }
            continue
        }

        # вариант 1: есть SetAction -> редактируем значение
        if ($null -ne $Selected.SetAction) {
            Clear-Host
            Write-Host "Редактирование параметра:" -ForegroundColor Cyan
            Write-Host "  $($Selected.DisplayName)" -ForegroundColor White
            if ($Selected.Key) { Write-Host "  Ключ: $($Selected.Key)" -ForegroundColor DarkGray }
            Write-Host "  Текущее значение: $($Selected.Value)" -ForegroundColor DarkGray
            Write-Host ""

            $NewValue = if ($Selected.InputType) {
                Read-FormattedInput -Prompt "Новое значение (Esc - отмена)" -Type $Selected.InputType -DefaultValue $Selected.Value
            } else {
                $Raw = Read-Host "Введите новое значение (Enter - отмена)"
                if ([string]::IsNullOrWhiteSpace($Raw)) { $null } else { $Raw.Trim() }
            }

            if ($null -ne $NewValue -and $NewValue -ne $Selected.Value) {
                if (& $Selected.SetAction $Selected.Key $NewValue) {
                    Write-Host "Значение обновлено на '$NewValue'" -ForegroundColor Green
                    Start-Sleep -Milliseconds 1500
                }
            }
        }
        # вариант 2: нет SetAction, но есть ClickAction -> выполняем действие
        elseif ($null -ne $Selected.ClickAction) {
            $ActionResult = & $Selected.ClickAction $Selected

            if ($ActionResult -is [int] -and $ActionResult -ne 0) {
                $NextStep = $ActionResult - [Math]::Sign($ActionResult)
                if ($NextStep -ne 0 -and -not $IsRoot) {
                    return $NextStep
                }
                return
            }
        }
        # вариант 3: ReadOnly -> ничего не делаем, просто остаемся в меню
    }
}


######################################################################
# ДЕКЛАРАТИВНОЕ ОПИСАНИЕ СТРУКТУРЫ МЕНЮ
######################################################################


################## ВЛОЖЕННЫЕ ПУНКТЫ МЕНЮ УСТАНОВКА ###################
$InstallItems = @(

    New-MenuItem -DisplayName ("Установить/переустановить скрипт MikroTik" + $script:SshSuffix) -ClickAction $(if ($script:CanUseSSH) {
        {
            if (-not (Connect-Mikrotik)) { return }

            Clear-Host

            if (-not(Confirm-Action -Title "Будет установлен скрипт QwertyK на MikroTik $script:HostBadge" -Message "Продолжить?")) { return }

            if (Install-MikrotikScript -Session $script:Session -DeviceInfo $script:MikrotikDeviceInfo) {
                Write-Host "`nГотово!"
            } else {
                Write-Host "`nУстановка скрипта отменена." -ForegroundColor Yellow
            }
            Read-Host "Нажмите Enter для возврата в меню"
        }
    })

    New-MenuItem -DisplayName ("Удалить скрипт MikroTik" + $script:SshSuffix) -ClickAction $(if ($script:CanUseSSH) {
        {
            if (-not (Connect-Mikrotik)) { return }

            Clear-Host

            Write-Host "Удаление скрипта с MikroTik $script:HostBadge удалит также и его настройки и адресные листы управляемых устройств" -BackgroundColor Red -ForegroundColor White

            if (-not(Confirm-Action -Title "Будет удален скрипт QwertyK и все его артефакты с MikroTik $script:HostBadge" -Message "Продолжить?")) { return }

            Write-Host "`nУдаление..."

            if (Uninstall-MikrotikScript -Session $script:Session) {
                Write-Host "`nГотово!"
            } else {
                Write-Host "`nЗавершено с ошибками."
            }
            
            Read-Host "Нажмите Enter для возврата в меню"
        }
    })

    New-MenuItem -DisplayName ""

    New-MenuItem -DisplayName "Установить/переустановить скрипт Агента Windows (PowerShell) на этот ПК" -ClickAction {
        Clear-Host

        Write-Host "Для настройки Агента требуется указать IPv4 адрес MikroTik, на котором установлен скрипт QwertyK"

        Write-Host ""

        $SessionIp = $null
        if ($null -ne $script:Session -and $script:Session.Connected) {
            if (Confirm-Action -Title "Обнаружена активная сессия с адресом $($script:Session.Host) $script:HostBadge" -Message "Использовать этот адрес при настройке Агента?" -DefaultYes) {
                $SessionIp = $script:Session.Host
            }
        }

        $SelectedIp = Get-RouterIpAddress -SelectedIp $SessionIp
        if (-not $SelectedIp) {
            return
        }

        Install-WindowsAgent -SelectedIp $SelectedIp -TargetDir $script:AgentTargetDir -TaskName $script:AgentTaskName
    }

    New-MenuItem -DisplayName "Удалить скрипт Агента Windows (PowerShell) с этого ПК" -ClickAction {

        Clear-Host

        Write-Host "Удаление скрипта Агента Windows для QwertyK с этого ПК" -BackgroundColor Red -ForegroundColor White

        if (-not(Confirm-Action -Title "С текущего ПК будет удален скрипт Агента Windows для QwertyK" -Message "Продолжить?")) { return }

        Uninstall-WindowsAgent -TargetDir $script:AgentTargetDir -TaskName $script:AgentTaskName
    }
)
################## ВЛОЖЕННЫЕ ПУНКТЫ МЕНЮ НАСТРОЙКА ###################
$SettingsItems = @(

    New-MenuItem -DisplayName "Текущее состояние и настройка параметров" -ClickAction {
        param($Item)
        Invoke-Menu -Title "$($Item.DisplayName)" -FetchCommand {
            # получаем данные из модуля и превращаем в элементы меню
            $Params = Get-MikrotikSettings -Session $script:Session
            if ($null -eq $Params) { return $null }
            foreach ($Param in $Params) {
                $Action = if (-not $Param.IsReadOnly) {
                    { param($k, $v) Set-MikrotikParam -Session $script:Session -Key $k -Value $v }
                }

                New-MenuItem -DisplayName $Param.DisplayName -DisplayValue $Param.DisplayValue -Key $Param.Key -Value $Param.Value -SetAction $Action -InputType $Param.InputType
            }
        }
    }

    New-MenuItem -DisplayName "Список управляемых устройств" -ClickAction {
        param($Item)
        Invoke-Menu -Title "$($Item.DisplayName)" -FetchCommand {
            # получаем данные из модуля и превращаем в элементы меню
            $Devices = Get-MikrotikManagedDevices -Session $script:Session
            if ($null -eq $Devices) { return $null }
            foreach ($Dev in $Devices) {
                $IsAddItem = [string]::IsNullOrEmpty($Dev.Key)

                $Action = if ($IsAddItem) {
                    { param($k, $v) $null = $k; Add-MikrotikManagedDevice -Session $script:Session -Value $v }
                } elseif (-not $Dev.IsReadOnly) {
                    { param($k, $v) Set-MikrotikManagedDevice -Session $script:Session -Key $k -Value $v }
                }

                $DelAction = if (-not $IsAddItem -and -not $Dev.IsReadOnly) {
                    { param($k) Remove-MikrotikManagedDevice -Session $script:Session -Key $k }
                }

                New-MenuItem -DisplayName $Dev.DisplayName -Key $Dev.Key -Value $Dev.Value -SetAction $Action -DeleteAction $DelAction -InputType $Dev.InputType
            }
        }
    }

)

######################## ПУНКТЫ ГЛАВНОГО МЕНЮ ########################
$MainItems = @(
    New-MenuItem -DisplayName "Установка и удаление" -ClickAction {
        param($Item)
        Invoke-Menu -Title "Главное меню > $($Item.DisplayName)" -StaticItems $InstallItems
    }
    New-MenuItem -DisplayName ("Текущее состояние и настройка" + $script:SshSuffix) -ClickAction $(if ($script:CanUseSSH) {
        {
            param($Item)
            # проверяем сессию сразу при входе в ветку Настройки
            if (-not (Connect-Mikrotik)) { return }
            Invoke-Menu -Title "Главное меню > $($Item.DisplayName)" -StaticItems $SettingsItems
        }
    })
    New-MenuItem -DisplayName ("Сохраненные учетные данные" + $script:SshSuffix) -ClickAction $(if ($script:CanUseSSH) {
        {
            param($Item)
            Invoke-Menu -Title "Главное меню > $($Item.DisplayName)" -FetchCommand {
                foreach ($Item in (Get-SavedMikrotikCredentials)) {
                    $DelAction = if (-not $Item.IsReadOnly) {
                        { param($k) Remove-SavedMikrotikCredential -Key $k }
                    }

                    $Click = if (-not $Item.IsReadOnly) {
                        {
                            param($MenuItem)
                            $TargetUser, $TargetIp = $MenuItem.DisplayName -split '@', 2

                            if ($null -ne $script:Session -and $script:Session.Connected -and
                                $script:Session.Host -eq $TargetIp -and
                                $script:Session.Credential.UserName -eq $TargetUser) {
                                
                                Clear-Host
                                Write-Host "Подключение к $script:HostBadge уже установлено" -ForegroundColor Yellow
                                Start-Sleep -Milliseconds 1500
                                return
                            }

                            if (Connect-Mikrotik -TargetIp $TargetIp -TargetUser $TargetUser -CredFilePath $MenuItem.Key) {
                                Write-Host "Подключение выполнено $script:HostBadge" -ForegroundColor Green
                                Start-Sleep -Milliseconds 1500
                                return -1 #выходим из меню кредов на уровень выше
                            }
                        }
                    }

                    New-MenuItem -DisplayName $Item.DisplayName -Key $Item.Key -ClickAction $Click -DeleteAction $DelAction
                }
            }
        }
    })

)

######################################################################
# ТОЧКА ВХОДА И ЗАКРЫТИЕ СЕССИИ
######################################################################


try {
    Invoke-Menu -Title "Главное меню" -StaticItems $MainItems -IsRoot
}
finally {
    # при выходе из главного меню закрываем SSH-сессию, если она была открыта
    if ($null -ne $script:Session -and $script:Session.Connected) {
        $null = Remove-SSHSession -SessionId $script:Session.SessionId -ErrorAction SilentlyContinue
    }
}
