# QwertyK v1.4

####################################### УСТАНОВКА #######################################
# создаем новый скрипт в меню System -> Script -> Add (+)
# вставляем туда содержимое этого файла целиком
# нажимаем Apply и Run Script
# готово
#
####################################### НАСТРОЙКИ #######################################

# время разрешенного использования устройств (ЧЧ:ММ:СС)
:local timeUsageLimit 01:00:00

# длительность обязательного перерыва (ЧЧ:ММ:СС)
:local timeCooldown 01:00:00

# эти адреса нужно поменять на свои, а если адресов больше, остальные можно создать вручную в соответствующем адресном листе через интерфейс, пример уже будет
:local adrListManagedDevices {"192.168.0.242"; "192.168.0.213"} 

# имя бриджа локальной сети, здесь нужно указать актуальное имя
:local bridgeNameLAN "bridge1"

# сколько пакетов в минуту принимаем за фоновый трафик
:local packetThreshold 150

# автоматически делать адреса из адресного листа статическими
:local isAutoMakeDhcpStatic true

# удалить все артефакты скрипта
:local isUninstallRequired false

####################################### КОНСТАНТЫ #######################################

# ИД в скобках это просто рандомное значение для уникальности
:local UID "24c6d2ba"
:local ruleCommentPcPing "count ICMP L70 from PC ($UID)"
:local ruleCommentPcPingDrop "drop ICMP L70 from PC ($UID)"
:local ruleCommentAllMdTraffic "count Parental control traffic ($UID)"
:local ruleCommentManagedDevicesRoute "mark Parental control for shaper ($UID)"
:local ruleCommentFastTrackBypass "fasttrack bypass for Parental control ($UID)"

:local ruleConnMarkFastTrackBypass "conn-bypass-fasttrack-md-$UID"
:local rulePacketMarkShaper "pkt-shaper-$UID"

:local scriptName "parental-control-$UID"
:local queueNameManagedDevices "parental-control-shaper-$UID"

:local adrListNameDyn "dynamic-block-md-$UID"
:local adrListNameManagedDevices "managed-devices-$UID"

#######################################  ПОЕХАЛИ  #######################################

:local requiresIntegrityCheck $isUninstallRequired

# проверяем тип переменной, чтобы вычитание времени работало корректно
:if ([:typeof $parentalControlUsageTime] != "time") do={
    :global parentalControlUsageTime 00:00:00
}

# проверяем тип переменной, чтобы вычитание времени работало корректно
:if ([:typeof $parentalControlTrafficStartTime] != "time") do={
    :global parentalControlTrafficStartTime [/system resource get uptime]
}

:local itemIdAllMdTrafficRule [/ip firewall mangle find comment=$ruleCommentAllMdTraffic]
:local itemIdPcPingRule [/ip firewall filter find comment=$ruleCommentPcPing]

# проверим, существуют ли элементы; т.к. они энергонезависимые и непосредственно задействованы в логике кода скрипта, на них и будем делать вывод о целостности
:if (([:len $itemIdAllMdTrafficRule] = 0) or ([:len $itemIdPcPingRule] = 0)) do={
    :set requiresIntegrityCheck true
}

:if (!$requiresIntegrityCheck) do={
    # основной блок логики
    
     # получаем количество пакетов за прошедшую минуту, чтобы определить, используется ли ТВ, смартфон или другое устройство
    :local packetsCountAllMd [/ip firewall mangle get value-name=packets $itemIdAllMdTrafficRule]
    
    # сбросим счетчик пакетов, чтобы в следующий раз проверить, был ли новый трафик
    /ip firewall mangle reset-counters $itemIdAllMdTrafficRule
    
    # получаем количество пакетов по пингам, чтобы определить, используется ли комп
    :local packetsCountPC [/ip firewall filter get value-name=packets $itemIdPcPingRule]
    
    # сбросим счетчик пакетов, чтобы в следующий раз проверить был ли новый трафик
    /ip firewall filter reset-counters $itemIdPcPingRule
    
    :local isShaperActive ([:len [/ip firewall address-list find list=$adrListNameDyn dynamic=yes]] > 0)
    
    # если значение счетчика не нулевое, значит, пинги от компа идут, то есть сеанс активен
    :if ($packetsCountPC != 0) do={
    
        # эта переменная уже используется ниже и наращивает счетчик активности, если она превышает packetThreshold
        :set packetsCountAllMd ($packetThreshold * 2)
    
    }
    
    # если ограничение скорости не активно и трафик выше фонового порога - наращиваем счетчик активности
    :if ((!$isShaperActive) && ($packetsCountAllMd > $packetThreshold)) do={
        
        # если только начали использовать после простоя (после периода охлаждения), запомним этот момент
        :if ($parentalControlUsageTime = 00:00:00) do={
            
            :log info "Parental control: Started tracking activity"
    
            :global parentalControlTrafficStartTime [/system resource get uptime]
        }
        
        :global parentalControlUsageTime ($parentalControlUsageTime + 00:01:00)
        
    }
    
    :local adrItemIds [/ip firewall address-list find list=$adrListNameManagedDevices]
    :local ipAddr
    :local leaseId
    
    # переводим динамические DHCP-аренды контролируемых устройств в статические, чтобы их IP не менялся
    :if ($isAutoMakeDhcpStatic) do={
        :foreach item in=$adrItemIds do={
            :set ipAddr [/ip firewall address-list get $item address]
            :if (![/ip firewall address-list get $item disabled]) do={
                :set leaseId [/ip dhcp-server lease find address=$ipAddr dynamic=yes]
            
                :if ([:len $leaseId] > 0) do={
                    :do {
                        /ip dhcp-server lease make-static $leaseId
                    } on-error={
                        :log warning "Parental control: Failed to make DHCP lease static (IP: $ipAddr)"
                    }
                }
            }
        }
    }
    
    # если лимит активности исчерпан, а ограничение еще не включено - обнуляем счетчик использования, фиксируем время старта перерыва и включаем шейпер
    :if ((!$isShaperActive) && ($parentalControlUsageTime >= $timeUsageLimit)) do={
        
        :global parentalControlTrafficStartTime [/system resource get uptime]
        :global parentalControlUsageTime 00:00:00
        
        # перенесем все записи из адресного листа adrListNameManagedDevices в динамический
        :foreach item in=$adrItemIds do={
            :set ipAddr [/ip firewall address-list get $item address]
            :if (![/ip firewall address-list get $item disabled]) do={
                /ip firewall address-list add list=$adrListNameDyn address=$ipAddr timeout=$timeCooldown
            }
        }
        
        :log info "Parental control: Traffic shaping enabled for $timeCooldown"
        
    }
    
    # ну это уже упоротость на всякий случай, если время охлаждения было уменьшено в период активности шейпера или при переполнении счетчика uptime
    :local currentUptime [/system resource get uptime]
    :if ($currentUptime < $parentalControlTrafficStartTime) do={
        :global parentalControlTrafficStartTime $currentUptime
    }
    
    # получаем время от момента последнего сброса счетчиков (от начала использования трафика после охлаждения)
    :local timeSinceResetLimit ($currentUptime - $parentalControlTrafficStartTime)
    
    # если с момента последнего использования прошло больше Х времени, тогда сбрасываем счетчики
    :if ($timeSinceResetLimit - $parentalControlUsageTime >= $timeCooldown) do={
        
        :global parentalControlUsageTime 00:00:00
        :global parentalControlTrafficStartTime [/system resource get uptime]
        
        :if ($isShaperActive) do={
            
            /ip firewall address-list remove [find list=$adrListNameDyn]
            
            :log info "Parental control: Traffic shaping prematurely disabled"
        }
    }
    
} else={
    # блок установки и удаления
    # найдем самого себя (этот скрипт)
    :local itemIdCurrentScript [/system script find source~$UID]
    
    :if ([:len $itemIdCurrentScript] = 0) do={
        # шта? мы не смогли найти себя?!!11 требуется экзорцист!
        :log error "Something went wrong, please check script manually"
        :error "Script aborted, check log"
    }
    
    # очищаем конфиг от правил и шейперов, чтобы не выискивать и перепроверять каждое правило на предмет его консистентности
    /ip firewall filter remove [find comment~$UID]
    /ip firewall mangle remove [find comment~$UID]
    /queue simple remove [find name~$UID]
    
    :if ($isUninstallRequired) do={
        /system scheduler remove [find name~$UID]
        /ip firewall address-list remove [find list~$UID]
        
        :global parentalControlUsageTime
        :set parentalControlUsageTime
        :global parentalControlTrafficStartTime
        :set parentalControlTrafficStartTime
        
        :log info "Parental control: Uninstall completed ($UID)";
        :return 0;
    }
    
    # поищем в планировщике задачу, запускающую текущий скрипт
    :local itemIdScheduledScript [/system scheduler find on-event~$scriptName]
    
    :if ([:len $itemIdScheduledScript] = 0) do={
        # не нашли задание в планировщике, создаем
        /system scheduler add interval=1m name=$scriptName on-event="/system script run $scriptName" policy=read,write,policy,test
    } else={
        # приведем в порядок имя задания и путь к скрипту
        :if (([/system scheduler get ($itemIdScheduledScript->0) name] != $scriptName) || ([/system scheduler get ($itemIdScheduledScript->0) on-event] != "/system script run $scriptName")) do={
            /system scheduler set ($itemIdScheduledScript->0) name=$scriptName on-event="/system script run $scriptName"
        }
    }
    
    # проверим, что скрипт назван по шаблону и переименуем, при необходимости
    :local scriptNameOld [/system script get ($itemIdCurrentScript->0) name]
    
    :if ($scriptNameOld != $scriptName) do={
        /system script set ($itemIdCurrentScript->0) name=$scriptName policy=read,write,policy,test
    }
    
    :local placeBeforeIdFilter
    :local placeBeforeIdMangle

    :local normalizeId do={
        # возвращаем пустое значение, если следующего ID не существует, иначе - сам ID
        :if ($1 = "*FFFFFFFF") do={
            :return [:nothing]
        }
        :return $1
    }
    
    # создаем шейпер
    :if ([:len [/queue simple find]] = 0) do={
        /queue simple add name=$queueNameManagedDevices packet-marks=$rulePacketMarkShaper target=$bridgeNameLAN max-limit=0/128k
    } else={
        /queue simple add name=$queueNameManagedDevices packet-marks=$rulePacketMarkShaper target=$bridgeNameLAN max-limit=0/128k place-before=([find]->0)
    }
    
    # для начала нам надо проверить, включен ли fasttrack
    # если включен fasttrack, пакеты будут идти мимо шейпера, поэтому нам нужно сделать байпас для fasttrack
    :local isFasttrackActive [/ip settings get ipv4-fasttrack-active]
    :local conMarkFasttrackFilter
    
    :if ($isFasttrackActive) do={
        # для начала найдем правило fasttrack-connection
        :set placeBeforeIdFilter ([/ip firewall filter find action=fasttrack-connection chain=forward]->0)
        
        # если connection-mark не указан, установим no-mark
        :set conMarkFasttrackFilter [/ip firewall filter get $placeBeforeIdFilter connection-mark]
        :if ([:len $conMarkFasttrackFilter] = 0) do={
            :set conMarkFasttrackFilter "no-mark"
            /ip firewall filter set $placeBeforeIdFilter connection-mark=$conMarkFasttrackFilter
        }
        
        # найдем первое статическое правило в мангле, если оно есть
        :set placeBeforeIdMangle ([/ip firewall mangle find dynamic=no]->0)
        
        # создаем байпас для fasttrack в мангле
        :if ([:len $placeBeforeIdMangle] = 0) do={
            :set placeBeforeIdMangle [/ip firewall mangle add action=mark-connection chain=prerouting connection-mark=no-mark comment=$ruleCommentFastTrackBypass new-connection-mark=$ruleConnMarkFastTrackBypass src-address-list=$adrListNameManagedDevices]
        } else={
            :set placeBeforeIdMangle [/ip firewall mangle add action=mark-connection chain=prerouting connection-mark=no-mark comment=$ruleCommentFastTrackBypass new-connection-mark=$ruleConnMarkFastTrackBypass src-address-list=$adrListNameManagedDevices place-before=$placeBeforeIdMangle]
        }
        
        # получим в мангле ИД следующего по списку правила, после байпаса
        :set placeBeforeIdMangle [$normalizeId ([/ip firewall mangle get $placeBeforeIdMangle]->".nextid")]
        
    }
    
    # если в fasttrack-connection была какая-то метка отличная от no-mark, будем создавать правило accept
    :if ($isFasttrackActive and ($conMarkFasttrackFilter != "no-mark")) do={
        :set placeBeforeIdFilter [/ip firewall filter add chain=forward action=accept connection-mark=$ruleConnMarkFastTrackBypass connection-state=established,related place-before=$placeBeforeIdFilter]
    }
    
    # правило отброса ICMP пакетов от компа, его положение зависит от fasttrack
    :if ([:len $placeBeforeIdFilter] = 0) do={
        :set placeBeforeIdFilter ([/ip firewall filter find dynamic=no]->0)
    }
    
    :if ([:len $placeBeforeIdFilter] = 0) do={
        :set placeBeforeIdFilter [/ip firewall filter add chain=input action=drop protocol=icmp packet-size=98 src-address-list=$adrListNameDyn comment=$ruleCommentPcPingDrop]
    } else={
        :set placeBeforeIdFilter [/ip firewall filter add chain=input action=drop protocol=icmp packet-size=98 src-address-list=$adrListNameDyn comment=$ruleCommentPcPingDrop place-before=$placeBeforeIdFilter]
    }
    
    # правило счетчика ICMP пакетов от компа
    :set placeBeforeIdFilter [/ip firewall filter add chain=input action=passthrough protocol=icmp packet-size=98 src-address-list=$adrListNameManagedDevices comment=$ruleCommentPcPing place-before=$placeBeforeIdFilter]
    
    # правило разметки пакетов для перенаправления на шейпер
    :if ([:len $placeBeforeIdMangle] = 0) do={
        :set placeBeforeIdMangle [/ip firewall mangle add action=mark-packet chain=postrouting dst-address-list=$adrListNameDyn new-packet-mark=$rulePacketMarkShaper comment=$ruleCommentManagedDevicesRoute]
    } else={
        :set placeBeforeIdMangle [/ip firewall mangle add action=mark-packet chain=postrouting dst-address-list=$adrListNameDyn new-packet-mark=$rulePacketMarkShaper comment=$ruleCommentManagedDevicesRoute place-before=$placeBeforeIdMangle]
    }
    
    # правило счетчика всех пакетов для управляемых устройств
    :set placeBeforeIdMangle [/ip firewall mangle add action=passthrough chain=postrouting dst-address-list=$adrListNameManagedDevices comment=$ruleCommentAllMdTraffic place-before=$placeBeforeIdMangle]
    
    # заполняем адресный лист устройств
    :foreach ipItem in=$adrListManagedDevices do={
        :if ([:len [/ip firewall address-list find list=$adrListNameManagedDevices address=$ipItem]] = 0) do={
            /ip firewall address-list add list=$adrListNameManagedDevices address=$ipItem
        }
    }
    
    :log info "Parental control: Installation completed ($UID)";
}
