# Parsec Monitor Switch

Parsec でリモート接続されたとき、物理モニターを自動で無効化し、切断時に再び有効化するスクリプト。

## 仕組み

- Parsec のログファイル (`%APPDATA%\Parsec\log.txt`) を監視
- リモートセッションの接続/切断イベントを検出
- [MultiMonitorTool](https://www.nirsoft.net/utils/multi_monitor_tool.html) で物理モニターの有効/無効を切り替え
- Parsec プロセスが停止した場合は安全装置として物理モニターを自動復帰

## インストール

### 前提条件

- Windows 10/11
- Parsec がインストール済み
- PowerShell 5.1 以上

### 手順

1. リポジトリをクローン:
   ```powershell
   git clone https://github.com/<your-username>/parsec-monitor-switch.git
   cd parsec-monitor-switch
   ```

2. 管理者権限の PowerShell で Install.ps1 を実行:
   ```powershell
   Set-ExecutionPolicy -ExecutionPolicy Bypass -Scope Process
   .\Install.ps1
   ```

3. インストーラーが自動で以下を実行:
   - MultiMonitorTool をダウンロード・展開 (`C:\Tools\MultiMonitorTool\`)
   - 物理モニターを自動検出（複数ある場合は選択）
   - 設定ファイルを生成 (`C:\Scripts\ParsecMonitorSwitch.json`)
   - メインスクリプトをコピー (`C:\Scripts\ParsecMonitorSwitch.ps1`)
   - タスクスケジューラにログオン時の自動起動タスクを登録

4. すぐに起動する場合:
   ```powershell
   Start-ScheduledTask -TaskName 'ParsecMonitorSwitch'
   ```

## ホットキー

| キー | 動作 |
|------|------|
| `Ctrl+Shift+F9` | ローカルオーバーライドのトグル |

ローカルオーバーライドが有効な間は、リモート接続中でも物理モニターが有効のままになります。
全セッション切断時またはParsec停止時に自動解除されます。

## ファイル構成

| パス | 説明 |
|------|------|
| `C:\Scripts\ParsecMonitorSwitch.ps1` | メインスクリプト（常駐） |
| `C:\Scripts\ParsecMonitorSwitch.json` | 設定ファイル |
| `C:\Scripts\ParsecMonitorSwitch.log` | ログファイル |
| `C:\Tools\MultiMonitorTool\` | MultiMonitorTool |

## 設定ファイル

`C:\Scripts\ParsecMonitorSwitch.json`:

```json
{
  "PhysicalMonitorId": "MONITOR\\XXXX\\{...}\\0005",
  "MultiMonitorToolPath": "C:\\Tools\\MultiMonitorTool\\MultiMonitorTool.exe",
  "ScriptLogFile": "C:\\Scripts\\ParsecMonitorSwitch.log"
}
```

`PhysicalMonitorId` は MultiMonitorTool の Monitor ID 形式で指定します。
Install.ps1 が自動検出しますが、手動で変更することもできます。

## アンインストール

管理者権限の PowerShell で:

```powershell
.\Uninstall.ps1
```

タスクスケジューラのタスク、スクリプト、設定、ログを削除します。
MultiMonitorTool の削除は確認プロンプトが表示されます。

## トラブルシューティング

### モニターが切り替わらない

1. ログファイル (`C:\Scripts\ParsecMonitorSwitch.log`) を確認
2. MultiMonitorTool が正しいパスにあるか確認
3. 設定ファイルの `PhysicalMonitorId` が正しいか確認:
   ```powershell
   C:\Tools\MultiMonitorTool\MultiMonitorTool.exe /scomma monitors.csv
   Import-Csv monitors.csv | Select-Object "Monitor ID", "Name", "Active"
   ```

### スクリプトが起動しない

1. タスクスケジューラで `ParsecMonitorSwitch` タスクの状態を確認
2. 手動実行でエラーを確認:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File C:\Scripts\ParsecMonitorSwitch.ps1
   ```

### 物理モニターが無効のまま戻らない

MultiMonitorTool で手動復帰:
```powershell
C:\Tools\MultiMonitorTool\MultiMonitorTool.exe /enable "MONITOR\..."
```
またはホットキー `Ctrl+Shift+F9` でローカルオーバーライドを有効化してください。
