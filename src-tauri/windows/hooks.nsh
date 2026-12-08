!macro NSIS_HOOK_POSTINSTALL
  ExecWait 'schtasks.exe /Create /TN "WB Sync Center Exit Monitor" /TR "\"$INSTDIR\sync-center.exe\" --monitor" /SC ONLOGON /RL LIMITED /F' $0
  ExecWait 'schtasks.exe /Run /TN "WB Sync Center Exit Monitor"' $1
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  ExecWait 'schtasks.exe /Delete /TN "WB Sync Center Exit Monitor" /F' $0
!macroend
