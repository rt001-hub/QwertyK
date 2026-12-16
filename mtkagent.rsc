# QwertyK v2.0

####################################### УСТАНОВКА #######################################
# создаем новый скрипт в меню System -> Script -> Add (+)
# вставляем туда содержимое этого файла целиком
# нажимаем Apply и Run Script
# готово
#
####################################### НАСТРОЙКИ #######################################

# основной набор настроек находится в IP -> DNS -> Static — это выключенные (disabled) записи с типом TXT (например, time-allowed-from)
# эти настройки можно изменять в любое время без необходимости вносить исправления в скрипт

# БОНУСНОЕ ВРЕМЯ
# глобальная переменная parentalControlBonusTime по умолчанию имеет значение 00:00:00
# ее можно найти и изменить в меню System -> Script -> Environment (хранится в ОЗУ до перезагрузки роутера)
# если требуется временно выдать бонус, укажите в этой переменной нужное время в формате ЧЧ:ММ:СС (например, 01:00:00 - один час)
# бонус отменяет все ограничения (ночные, дневные, перерывы) на указанный период
# каждую минуту при наличии активного трафика время в переменной уменьшается, а при достижении 00:00:00 ограничения возвращаются в обычный режим

# адреса управляемых устройств
# не обязательно, можно заполнить вручную позже уже в самом адресном листе
# формат заполнения вот такой, если что {"192.168.0.242"; "192.168.0.213"} 
:local adrListManagedDevices ({})

# имя бриджа локальной сети; если у вас несколько бриджей, здесь нужно указать имя конкретного, а если он всего один - скрипт найдет его сам
# например, :local bridgeNameLAN "bridge2"
:local bridgeNameLAN

# режим удаления всех артефактов скрипта, кроме самого скрипта
:local isUninstallRequired false

# если такая переменная есть, то ее значение в приоритете; проверяем наличие именно так и никак иначе
:if ([:len [/system script environment find name="parentalControlUninstall"]] > 0) do={
    :global parentalControlUninstall
    :if ([:typeof $parentalControlUninstall] = "bool") do={
        :set isUninstallRequired $parentalControlUninstall
    }
}

####################################### КОНСТАНТЫ #######################################

# ИД в скобках - это просто рандомное значение для уникальности
:local UID "24c6d2ba"

:local ruleCommentPcPing "count ICMP L70 from PC ($UID)"
:local ruleCommentPcPingDrop "drop ICMP L70 from PC ($UID)"
:local ruleCommentAllMdTraffic "count Parental control traffic ($UID)"
:local ruleCommentManagedDevicesRoute "mark Parental control for shaper ($UID)"
:local ruleCommentFastTrackBypass "fasttrack bypass for Parental control ($UID)"
:local ruleCommentPcPingTtl "change TTL for PC ping reply ($UID)"

:local ruleConnMarkFastTrackBypass "conn-bypass-fasttrack-md-$UID"
:local rulePacketMarkShaper "pkt-shaper-$UID"

:local scriptName "parental-control-$UID"
:local queueNameManagedDevices "parental-control-shaper-$UID"

:local adrListNameDyn "dynamic-block-md-$UID"
:local adrListNameManagedDevices "managed-devices-$UID"

:local dnsStaticNameAllowedFrom "time-allowed-from-$UID"
:local dnsStaticNameAllowedUntil "time-allowed-until-$UID"
:local dnsStaticNameDailyLimit "time-daily-limit-$UID"
:local dnsStaticNameSessionLimit "time-session-limit-$UID"
:local dnsStaticNameCooldown "time-cooldown-$UID"
:local dnsStaticNameIdlePacketThreshold "idle-packet-threshold-$UID"
:local dnsStaticNameAutoMakeDhcpStatic "auto-make-dhcp-static-$UID"

#######################################  ПОЕХАЛИ  #######################################

:local getParam do={
    :local id [/ip dns static find name=$paramName]
    :if ([:len $id] > 0) do={
        :return [/ip dns static get ($id->0) text]
    }
    :if ([:len $default] > 0) do={
        /ip dns static add name=$paramName type=TXT text=$default disabled=yes
    }
    :return $default
}

:local requiresIntegrityCheck $isUninstallRequired

:local timeAllowedFrom [:totime [$getParam paramName=$dnsStaticNameAllowedFrom default="08:00:00"]]
:local timeAllowedUntil [:totime [$getParam paramName=$dnsStaticNameAllowedUntil default="20:30:00"]]
:local timeDailyLimit [:totime [$getParam paramName=$dnsStaticNameDailyLimit default="03:00:00"]]
:local timeSessionLimit [:totime [$getParam paramName=$dnsStaticNameSessionLimit default="01:00:00"]]
:local timeCooldown [:totime [$getParam paramName=$dnsStaticNameCooldown default="01:00:00"]]
:local idlePacketThreshold [:tonum  [$getParam paramName=$dnsStaticNameIdlePacketThreshold default="150"]]
# :tobool не работает, поэтому вот так
:local autoMakeDhcpStatic ([$getParam paramName=$dnsStaticNameAutoMakeDhcpStatic default="true"]="true")

:global parentalControlDailyUsageTime
:global parentalControlSessionUsageTime
:global parentalControlTrafficStartTime
:global parentalControlBonusTime

# проверяем тип переменных, чтобы вычитание времени работало корректно
:if ([:typeof $parentalControlDailyUsageTime] != "time") do={
    :set parentalControlDailyUsageTime 00:00:00
}

:if ([:typeof $parentalControlSessionUsageTime] != "time") do={
    :set parentalControlSessionUsageTime 00:00:00
}

:if ([:typeof $parentalControlTrafficStartTime] != "time") do={
    :set parentalControlTrafficStartTime [/system resource get uptime]
}

:if ([:typeof $parentalControlBonusTime] != "time") do={
    :set parentalControlBonusTime 00:00:00
}

:local itemIdAllMdTrafficRule [/ip firewall mangle find comment=$ruleCommentAllMdTraffic]
:local itemIdPcPingRule [/ip firewall filter find comment=$ruleCommentPcPing]

# проверим, существуют ли элементы; т.к. они энергонезависимые и непосредственно задействованы в логике кода скрипта, на них и будем делать вывод о целостности
:if (([:len $itemIdAllMdTrafficRule] = 0) or ([:len $itemIdPcPingRule] = 0)) do={
    :set requiresIntegrityCheck true
}

:if (!$requiresIntegrityCheck) do={
    # основной блок логики
    
    :local adrItemIds [/ip firewall address-list find list=$adrListNameManagedDevices]
    :local ipAddr
    :local leaseId
    
    # переводим динамические DHCP-аренды контролируемых устройств в статические, чтобы их IP не менялся
    :if ($autoMakeDhcpStatic) do={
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
    
    # получаем количество пакетов за прошедшую минуту, чтобы определить, используется ли ТВ, смартфон или другое устройство
    :local packetsCountAllMd [/ip firewall mangle get value-name=packets $itemIdAllMdTrafficRule]
    
    # сбросим счетчик пакетов, чтобы в следующий раз проверить, был ли новый трафик
    /ip firewall mangle reset-counters $itemIdAllMdTrafficRule
    
    # получаем количество пакетов по пингам, чтобы определить, используется ли комп
    :local packetsCountPC [/ip firewall filter get value-name=packets $itemIdPcPingRule]
    
    # сбросим счетчик пакетов, чтобы в следующий раз проверить, был ли новый трафик
    /ip firewall filter reset-counters $itemIdPcPingRule
    
    :local currentTime [/system clock get time]
    
    # считаем, сколько времени осталось до завтрашнего timeAllowedFrom
    :local timeUntilMorning 00:00:00
    :if ($currentTime < $timeAllowedFrom) do={
        :set timeUntilMorning ($timeAllowedFrom - $currentTime)
    } else={
        :set timeUntilMorning ((24:00:00 - $currentTime) + $timeAllowedFrom)
    }
    
    :local isShaperActive ([:len [/ip firewall address-list find list=$adrListNameDyn dynamic=yes]] > 0)
    :local isAllowedTime (($currentTime >= $timeAllowedFrom) and ($currentTime < $timeAllowedUntil))
    :local hasBonus ($parentalControlBonusTime > 00:00:00)
    
    :if ($isAllowedTime or $hasBonus) do={
        
        # снимаем блокировки, если есть бонус
        :if ($hasBonus and $isShaperActive) do={
            /ip firewall address-list remove [find list=$adrListNameDyn]
            :set isShaperActive false
            :log info "Parental control: Traffic shaping disabled due to bonus time ($parentalControlBonusTime)"
        }
        
        # если значение счетчика не нулевое, значит, пинги от компа идут, то есть сеанс активен
        :if ($packetsCountPC != 0) do={
        
            # эта переменная уже используется ниже и наращивает счетчик активности, если она превышает idlePacketThreshold
            :set packetsCountAllMd ($idlePacketThreshold * 2)
        
        }
        
        # если ограничение скорости не активно и трафик выше фонового порога - наращиваем счетчик активности
        :if ((!$isShaperActive) && ($packetsCountAllMd > $idlePacketThreshold)) do={
            
            :if ($hasBonus) do={
                :global parentalControlBonusTime ($parentalControlBonusTime - 00:01:00)
                # сдвигаем старт сессии на 1 мин, чтобы время бонуса не засчиталось как простой (idle)
                :global parentalControlTrafficStartTime ($parentalControlTrafficStartTime + 00:01:00)
            } else={
                # если только начали использовать после простоя (после периода охлаждения), запомним этот момент
                :if ($parentalControlSessionUsageTime = 00:00:00) do={
                    
                    :log info "Parental control: Started tracking activity"
            
                    :global parentalControlTrafficStartTime [/system resource get uptime]
                }
                
                :global parentalControlSessionUsageTime ($parentalControlSessionUsageTime + 00:01:00)
                :global parentalControlDailyUsageTime   ($parentalControlDailyUsageTime   + 00:01:00)
            }
            
        }
        
        # если лимит активности исчерпан, а ограничение еще не включено - обнуляем счетчик использования, фиксируем время старта перерыва и включаем шейпер
        :if ((!$isShaperActive) and (!$hasBonus) and (($parentalControlSessionUsageTime >= $timeSessionLimit) or ($parentalControlDailyUsageTime >= $timeDailyLimit))) do={
            
            :global parentalControlTrafficStartTime [/system resource get uptime]
            :global parentalControlSessionUsageTime 00:00:00
            
            # определяем длительность блокировки: до следующего дня (если кончился дневной лимит) или на timeCooldown (если кончилась сессия)
            # блокируем сразу до утра, если сессионный перерыв заходит в ночное время
            :local blockTimeout $timeCooldown
            :if (($parentalControlDailyUsageTime >= $timeDailyLimit) or (($currentTime + $timeCooldown) >= $timeAllowedUntil)) do={
                :set blockTimeout $timeUntilMorning
            }
            
            # перенесем все записи из адресного листа adrListNameManagedDevices в динамический
            :foreach item in=$adrItemIds do={
                :set ipAddr [/ip firewall address-list get $item address]
                :if (![/ip firewall address-list get $item disabled]) do={
                    /ip firewall address-list add list=$adrListNameDyn address=$ipAddr timeout=$blockTimeout
                }
            }
            
            :log info "Parental control: Traffic shaping enabled for $blockTimeout"
        }
        
        :local currentUptime [/system resource get uptime]
        
        # ну это уже упоротость, на всякий случай, если переполнился счетчик uptime
        :if ($currentUptime < $parentalControlTrafficStartTime) do={
            :global parentalControlTrafficStartTime ($currentUptime - $parentalControlSessionUsageTime)
        } else={    
            # получаем время от момента последнего сброса счетчиков (от начала использования трафика после охлаждения)
            :local timeSinceResetLimit ($currentUptime - $parentalControlTrafficStartTime)
            
            # если время простоя больше или равно времени охлаждения, тогда сбрасываем счетчики
            :if ($timeSinceResetLimit - $parentalControlSessionUsageTime > $timeCooldown) do={
                :if ($parentalControlDailyUsageTime < $timeDailyLimit) do={
                    :if (($parentalControlSessionUsageTime > 00:00:00) or ($isShaperActive)) do={
                    
                        :global parentalControlSessionUsageTime 00:00:00
                        :global parentalControlTrafficStartTime $currentUptime
                        
                        :if ($isShaperActive) do={
                            
                            /ip firewall address-list remove [find list=$adrListNameDyn]
                            
                            :log info "Parental control: Traffic shaping prematurely disabled"
                        }
                    }
                }
            }
        }
    } else={
        # проверяем, нужно ли включить шейпер ИЛИ обновить таймаут (если в настройках сдвинули утреннее время)
        :local needUpdateList (!$isShaperActive)
        :if ($isShaperActive) do={
            :local dynId ([/ip firewall address-list find list=$adrListNameDyn dynamic=yes]->0)
            :local curTimeout [/ip firewall address-list get $dynId timeout]
            # допуск 2 минуты, чтобы избежать ложного срабатывания из-за погрешности минутного запуска планировщика
            :if ((($curTimeout > $timeUntilMorning) and (($curTimeout - $timeUntilMorning) > 00:02:00)) or (($timeUntilMorning > $curTimeout) and (($timeUntilMorning - $curTimeout) > 00:02:00))) do={
                :set needUpdateList true
            }
        }
        
        :if ($needUpdateList) do={
            /ip firewall address-list remove [find list=$adrListNameDyn]
            :foreach item in=$adrItemIds do={
                :set ipAddr [/ip firewall address-list get $item address]
                :if (![/ip firewall address-list get $item disabled]) do={
                    /ip firewall address-list add list=$adrListNameDyn address=$ipAddr timeout=$timeUntilMorning
                }
            }
            :log info "Parental control: Night shaping enabled until $timeAllowedFrom ($timeUntilMorning)"
        }
        
        # сбрасываем дневной и сессионный счетчики после полуночи (с наступлением нового календарного дня)
        :if ($currentTime < $timeAllowedFrom) do={
            :if (($parentalControlDailyUsageTime > 00:00:00) or ($parentalControlSessionUsageTime > 00:00:00)) do={
                :global parentalControlDailyUsageTime 00:00:00
                :global parentalControlSessionUsageTime 00:00:00
            }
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
    
    # очищаем конфиг от правил и шейперов, чтобы не выискивать и не перепроверять каждое правило на предмет его консистентности
    /ip firewall filter remove [find comment~$UID]
    /ip firewall mangle remove [find comment~$UID]
    /queue simple remove [find name~$UID]
    
    :if ($isUninstallRequired) do={
        /system scheduler remove [find name~$UID]
        /ip firewall address-list remove [find list~$UID]
        /ip dns static remove [find name~$UID]
        
        :global parentalControlSessionUsageTime
        :set parentalControlSessionUsageTime
        :global parentalControlTrafficStartTime
        :set parentalControlTrafficStartTime
        :global parentalControlDailyUsageTime
        :set parentalControlDailyUsageTime
        :global parentalControlBonusTime
        :set parentalControlBonusTime
        
        :global parentalControlUninstall
        :set parentalControlUninstall
        :global parentalControlInitDevices
        :set parentalControlInitDevices
        :global parentalControlInitBridgeName
        :set parentalControlInitBridgeName
        
        :log info "Parental control: Uninstall completed ($UID)"
    } else={
    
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
        
        # проверим, что скрипт назван по шаблону и переименуем при необходимости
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
        
        # здесь мы перекрываем значение bridgeNameLAN значением из глобалки, если она есть (скрипт устанавливается командой)
        :if ([:len [/system script environment find name="parentalControlInitBridgeName"]] > 0) do={
            :global parentalControlInitBridgeName
            :if ([:typeof $parentalControlInitBridgeName] = "str") do={
                :set bridgeNameLAN $parentalControlInitBridgeName
                :set parentalControlInitBridgeName
            }
        }
        
        # пытаемся определить имя бриджа автоматически, если он один
        :if ([:len $bridgeNameLAN] = 0) do={
            :local bridges [/interface bridge find]
            :if ([:len $bridges] = 1) do={
                :set bridgeNameLAN [/interface bridge get ($bridges->0) name]
            }
        }
        
        # если бриджей несколько, а пользователь ничего не указал ни через глобалку, ни через локалку
        :if ([:len $bridgeNameLAN] = 0) do={
            :log error "Parental control: LAN bridge not specified or multiple bridges found"
            :error "LAN bridge is not specified"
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
        
        :if ($isFasttrackActive) do={
            # для начала найдем правило fasttrack-connection
            :set placeBeforeIdFilter ([/ip firewall filter find action=fasttrack-connection chain=forward]->0)
            
            # если connection-mark не указан, установим no-mark
            :local conMarkFasttrackFilter [/ip firewall filter get $placeBeforeIdFilter connection-mark]
            :if ([:len $conMarkFasttrackFilter] = 0) do={
                :set conMarkFasttrackFilter "no-mark"
                /ip firewall filter set $placeBeforeIdFilter connection-mark=$conMarkFasttrackFilter
            } else={
                # если в fasttrack-connection была какая-то метка, отличная от no-mark, будем создавать свое правило accept
                :set placeBeforeIdFilter [/ip firewall filter add chain=forward action=accept connection-mark=$ruleConnMarkFastTrackBypass connection-state=established,related comment=$ruleCommentFastTrackBypass place-before=$placeBeforeIdFilter]
            }
            
            # найдем первое статическое правило в мангле, если оно есть
            :set placeBeforeIdMangle ([/ip firewall mangle find dynamic=no]->0)
            
            # создаем байпас для fasttrack в мангле
            :if ([:len $placeBeforeIdMangle] = 0) do={
                :set placeBeforeIdMangle [/ip firewall mangle add action=mark-connection chain=prerouting connection-mark=no-mark comment=$ruleCommentFastTrackBypass new-connection-mark=$ruleConnMarkFastTrackBypass src-address-list=$adrListNameManagedDevices]
            } else={
                :set placeBeforeIdMangle [/ip firewall mangle add action=mark-connection chain=prerouting connection-mark=no-mark comment=$ruleCommentFastTrackBypass new-connection-mark=$ruleConnMarkFastTrackBypass src-address-list=$adrListNameManagedDevices place-before=$placeBeforeIdMangle]
            }
            
            # получим в мангле ИД следующего по списку правила после байпаса
            :set placeBeforeIdMangle [$normalizeId ([/ip firewall mangle get $placeBeforeIdMangle]->".nextid")]
            
        }
        
        # попробуем найти существующие правила для цепочки input
        :set placeBeforeIdFilter ([/ip firewall filter find chain=input action=accept connection-state="established,related,untracked"]->0)
        :if ([:len $placeBeforeIdFilter] = 0) do={
            :set placeBeforeIdFilter ([/ip firewall filter find chain=input action=accept]->0)
        }
        
        # правило отброса ICMP пакетов от компа, его положение зависит от цепочки input, если она есть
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
        
        # правило изменения TTL в ответах на пинг
        :set placeBeforeIdMangle [/ip firewall mangle add action=change-ttl chain=output protocol=icmp icmp-options=0:0 packet-size=98 dst-address-list=$adrListNameManagedDevices new-ttl=set:191 comment=$ruleCommentPcPingTtl place-before=$placeBeforeIdMangle]
        
        # перекрываем список адресов для управляемых устройств adrListManagedDevices значениями из глобалки, если она есть (скрипт устанавливается командой)
        :if ([:len [/system script environment find name="parentalControlInitDevices"]] > 0) do={
            :global parentalControlInitDevices
            :if ([:typeof $parentalControlInitDevices] = "array") do={
                :set adrListManagedDevices $parentalControlInitDevices
                :set parentalControlInitDevices
            }
        }
        
        # заполняем адресный лист устройств
        :foreach ipItem in=$adrListManagedDevices do={
            :if ([:len [/ip firewall address-list find list=$adrListNameManagedDevices address=$ipItem]] = 0) do={
                /ip firewall address-list add list=$adrListNameManagedDevices address=$ipItem
            }
        }
        
        :log info "Parental control: Installation completed ($UID)"
    }
}