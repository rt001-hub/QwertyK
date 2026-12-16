######################################################################
# МОДУЛЬ УСТАНОВКИ АГЕНТА WINDOWS (winactrl.psm1)
# QwertyK v2.0
######################################################################

function Install-WindowsAgent {
    param (
        [Parameter(Mandatory)]
        $SelectedIp,
        [Parameter(Mandatory)]
        [string]$TargetDir,
        [Parameter(Mandatory)]
        [string]$TaskName
    )

    $SourcePath = Join-Path -Path $PSScriptRoot -ChildPath "winagent.ps1"
    $TargetPath = Join-Path -Path $TargetDir -ChildPath "winagent.ps1"

    Write-Host "`nПодготавливается копирование файла"
    Write-Host "Источник: " -ForegroundColor Yellow -NoNewline
    Write-Host $SourcePath
    Write-Host "Целевой путь: " -ForegroundColor Yellow -NoNewline
    Write-Host $TargetPath

    if (-not (Confirm-Action -Title "Будет создана папка $TargetDir (если не существует), файл скрипта будет скопирован в целевую папку и зарегистрирован в планировщике заданий" -Message "Продолжить?" -DefaultYes)) {
        Write-Host "`nУстановка отменена. Возврат в главное меню..."
        Start-Sleep -Milliseconds 1500
        return
    }

    Write-Host "`nХод выполнения:"

    # проверяем/создаем папку
    if (-not (Test-Path -Path $TargetDir)) {
        $null = New-Item -Path $TargetDir -ItemType Directory -Force -ErrorAction Stop
        Write-Host "Создана папка: $TargetDir"
    }
    # если папка уже была - проверяем наличие файла в ней
    elseif (Test-Path -Path $TargetPath) {
        # файл существует: ищем задачу и останавливаем, если она запущена
        $ExistingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($ExistingTask -and $ExistingTask.State -eq 'Running') {
            Stop-ScheduledTask -TaskName $TaskName -ErrorAction Stop
            Write-Host "Выполняющаяся задача '$TaskName' остановлена перед обновлением"
        }
    }

    # копируем файл (если он запускается не из целевой папки)
    if ($SourcePath -ne $TargetPath) {
        Copy-Item -Path $SourcePath -Destination $TargetPath -Force -ErrorAction Stop
        Write-Host "Файл скрипта скопирован в: $TargetPath"
    }

    $Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$TargetPath`" -TargetIp `"$SelectedIp`""

    $Action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $Arguments
    $Trigger = New-ScheduledTaskTrigger -AtLogOn
    $Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
    # для обратной совместимости на старых версиях винды, флажок Остановить задачу, выполняемую дольше Х
    $Settings.ExecutionTimeLimit = "PT0S"

    $null = Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Settings $Settings -User "NT AUTHORITY\SYSTEM" -RunLevel Highest -Force -ErrorAction Stop
    Write-Host "Задача '$TaskName' успешно создана"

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
    Write-Host "Ограничение доступа к файлу установлены (только для SYSTEM и группы Администраторы)"

    if (Confirm-Action -Message "Запустить только что созданное задание $TaskName?" -DefaultYes) {
        Start-ScheduledTask -TaskName $TaskName -ErrorAction Stop
        Write-Host "Задание '$TaskName' успешно запущено"
    }

    Write-Host "`nУстановка завершена"
    Read-Host "`nНажмите Enter для возврата"
}

function Uninstall-WindowsAgent {
    param (
        [Parameter(Mandatory)]
        [string]$TargetDir,
        [Parameter(Mandatory)]
        [string]$TaskName
    )

    $TargetPath = Join-Path -Path $TargetDir -ChildPath "winagent.ps1"

    Write-Host "`nХод выполнения:"

    # удаляем задачу из планировщика
    $Task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($Task) {
        if ($Task.State -eq 'Running') {
            $Task | Stop-ScheduledTask -ErrorAction Stop
            Write-Host "Выполняющаяся задача $TaskName остановлена"
        }

        $Task | Unregister-ScheduledTask -Confirm:$false -ErrorAction Stop
        Write-Host "Задача $TaskName успешно удалена из планировщика"
    } else {
        Write-Host "Задача $TaskName не найдена в планировщике"
    }

    # удаляем файл скрипта
    if (Test-Path -Path $TargetPath) {
        Remove-Item -Path $TargetPath -Force -ErrorAction Stop
        Write-Host "Файл скрипта успешно удален: $TargetPath"
    } else {
        Write-Host "Файл скрипта $TargetPath не найден"
    }

    # удаляем папку если в ней больше нет других файлов
    if (Test-Path -Path $TargetDir -PathType Container) {

        # получаем содержимое с учетом скрытых и системных файлов (-Force)
        $items = Get-ChildItem -Path $TargetDir -Force

        if ($items.Count -eq 0) {
            Remove-Item -Path $TargetDir -Force
            Write-Host "Пустая папка $TargetDir успешно удалена"
        } else {
            Write-Host "Не удалось удалить папку $TargetDir, она содержит другие файлы"
        }

    } else {
        Write-Host "Папка $TargetDir не найдена"
    }

    Write-Host "`nУдаление Агента завершено"
    Read-Host "`nНажмите Enter для возврата"
}
