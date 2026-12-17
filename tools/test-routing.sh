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
print("Tool protocol tests passed")
SWIFT
swiftc ELIS/ToolProtocol.swift ELIS/AlarmCommand.swift "$P/main.swift" -o "$P/test"
"$P/test"
