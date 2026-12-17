#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
P="$(mktemp -d)"
trap 'rm -rf "$P"' EXIT
cat > "$P/main.swift" <<'SWIFT'
import Foundation
func parse(_ s: String) -> ToolCall? { ModelDecision.parse(s)?.call }
precondition(parse(#"{"tool":"weather","arg":"Москва","n":2}"#) == ToolCall(tool: .weather, arg: "Москва", n: 2))
precondition(parse(#"{"tool":"weather","arg":"","n":0}"#)?.valid == true)
precondition(parse(#"{"tool":"timer","n":300}"#) == ToolCall(tool: .timer, n: 300))
precondition(parse(#"{"tool":"alarm_at","n":7,"m":30,"day":1}"#)?.valid == true)
precondition(parse(#"{"tool":"alarm_cancel","arg":"timer","all":true}"#)?.valid == true)
precondition(parse(#"{"tool":"timer","n":-5}"#) == nil)
precondition(parse(#"{"tool":"alarm_at","n":27,"m":30,"day":0}"#) == nil)
precondition(parse(#"{"tool":"weather","arg":"X","n":99}"#) == nil)
precondition(parse(#"{"tool":"arbitrary_shell","arg":"ls"}"#) == nil)
precondition(parse(#"{"tool":"reminder_add","arg":""}"#) == nil)
precondition(ModelDecision.parse(#"{"answer":"Привет! Чем помочь?"}"#)?.answer == "Привет! Чем помочь?")
let now = Date()
precondition(AlarmCommand.schedule(seconds: 300, timer: true).date(now: now) == now.addingTimeInterval(300))
precondition(parse(#"{"tool":"camera_read"}"#)?.tool == .camera_read)
precondition(parse(#"{"tool":"route","arg":"кафе"}"#)?.tool == .route)
precondition(parse(#"{"tool":"sms","arg":"Анна","text":"Привет"}"#)?.text == "Привет")
precondition(parse(#"{"tool":"brightness","n":101}"#) == nil)
precondition(parse(#"{"tool":"flashlight","n":1}"#)?.valid == true)
precondition(ArgumentGuard.explicitDuration("Элис, посадь бузинок через 10 секунд.") == 10)
precondition(ArgumentGuard.explicitDuration("через 1 час 30 минут") == 5400)
precondition(!ArgumentGuard.namedPlaceMentioned("Москва", in: "В чём выйти погулять?"))
precondition(ArgumentGuard.namedPlaceMentioned("Москва", in: "Какая погода в Москве?"))
print("Tool protocol tests passed")
SWIFT
swiftc ELIS/ToolProtocol.swift ELIS/AlarmCommand.swift ELIS/ArgumentGuard.swift "$P/main.swift" -o "$P/test"
"$P/test"
