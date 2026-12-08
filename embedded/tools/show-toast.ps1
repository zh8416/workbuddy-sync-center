#Requires -Version 5.1
param(
    [string]$Title = "WorkBuddy 已退出",
    [string]$Body = "对话改动可能尚未推送，请打开同步中心执行 PUSH。",
    [string]$Aumid = "com.wbsync.center"
)

$ErrorActionPreference = "Stop"
try {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType=WindowsRuntime] | Out-Null
    [Windows.UI.Notifications.ToastNotification, Windows.UI.Notifications, ContentType=WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom, ContentType=WindowsRuntime] | Out-Null
    [Windows.UI.Notifications.NotificationSetting, Windows.UI.Notifications, ContentType=WindowsRuntime] | Out-Null

    $t = [System.Security.SecurityElement]::Escape($Title)
    $b = [System.Security.SecurityElement]::Escape($Body)
    $xml = '<toast duration="Long"><visual><binding template="ToastGeneric"><text>' + $t + '</text><text>' + $b + '</text></binding></visual></toast>'

    $doc = New-Object Windows.Data.Xml.Dom.XmlDocument
    $doc.LoadXml($xml)

    $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($Aumid)
    if ($notifier.Setting -ne [Windows.UI.Notifications.NotificationSetting]::Enabled) { exit 2 }

    $toast = New-Object Windows.UI.Notifications.ToastNotification($doc)
    $notifier.Show($toast)
    exit 0
} catch {
    exit 1
}
