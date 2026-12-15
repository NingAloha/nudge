#!/bin/bash
# Compile only. Neither target starts the app or makes requests during compilation.
set -euo pipefail
if [[ $# -ne 2 ]]; then
  echo "Usage: bash build.sh offline|live OUTPUT" >&2
  exit 2
fi
case "$1" in
  offline) entry=(Tests/{ReminderChecks,AgentChecks,TrashChecks,ImageScheduleChecks}.swift) ;;
  live) entry=(Tests/LiveChecks.swift) ;;
  *) echo "Unknown test target: $1" >&2; exit 2 ;;
esac

output=$2
if [[ $output != /* ]]; then output="$PWD/$output"; fi
cd "$(dirname "$0")/.."

# Both entry points must exercise the same production code. Keep UI, Keychain and
# the production ModelContainer out of the standalone test binaries.
sources=(
  Nudge/Models/*.swift
  Nudge/Prompts/*.swift
  Nudge/Services/{AgentTrials,ClarificationDraft,CloudSync,DeadlineDraft,NotificationManager,OpenAIClient}.swift
  Nudge/Services/{ImageScheduleDraft,NudgeKernel,NudgeOrchestrator,ScheduleImage,OfflineReplyResolver}.swift
  Nudge/Services/{OverdueDraft,ScheduleQuery,ScheduleClear,ScheduleCommit,SimpleCapture,SimpleReminder,TurnReview}.swift
)
flags=(-D DEBUG)
if [[ "$1" == offline && ${NUDGE_ICLOUD:-NO} == YES ]]; then
  flags+=(-D NUDGE_CLOUDKIT)
fi
xcrun swiftc "${flags[@]}" -swift-version 5 -default-isolation MainActor \
  "${sources[@]}" "${entry[@]}" -o "$output"
