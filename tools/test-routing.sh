#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
P="$(mktemp -d)"
trap 'rm -rf "$P"' EXIT
cat > "$P/main.swift" <<'SWIFT'
import Foundation
precondition(CommandRouting.isWeather("Элис, сколько градусов?"))
precondition(CommandRouting.isWeather("Какая температура на улице?"))
precondition(!CommandRouting.isWeather("Сколько градусов в треугольнике?"))
precondition(CommandRouting.isWeather("А завтра?", followup: true))
precondition(!CommandRouting.isWeather("А завтра?"))
precondition(AlarmCommand.parse("Поставь таймер на пять минут") == .schedule(seconds: 300, timer: true))
precondition(AlarmCommand.parse("Разбуди меня через десять минут") == .schedule(seconds: 600, timer: false))
precondition(AlarmCommand.parse("Будильник на 07:30") == .clock(hour: 7, minute: 30, tomorrow: false, today: false))
precondition(AlarmCommand.parse("Поставь будильник на семь тридцать") == .clock(hour: 7, minute: 30, tomorrow: false, today: false))
precondition(AlarmCommand.parse("Отмени таймер") == .cancel)
precondition(AlarmCommand.parse("Что такое будильник?") == nil)
print("Command routing tests passed")
SWIFT
swiftc ELIS/CommandRouting.swift "$P/main.swift" -o "$P/test"
"$P/test"
