# NAS小玩法：利用Windows电脑网络唤醒实现 Siri 开关机

不用买智能开机卡，不折腾公网穿透！通过 **飞牛 NAS Home Assistant + Wake-on-LAN + 单用途受限 SSH + Win11 倒计时取消弹窗**，实现喊一声 Siri 开关 Windows 笔记本——取消关机后 Apple「家庭」开关 **1 秒内回弹同步**。

> **安全提醒**：本仓库全部脚本和配置均为**脱敏模板**，请先将所有 `<...>` 占位符替换为你自己的真实参数，并妥善保管 SSH 私钥 `ha_wol_ed25519` 与 `<WEBHOOK_ID>`，**切勿提交真实私钥或 Webhook ID 到任何公开仓库！**

---

## 架构链路

```text
Siri / Apple「家庭」 ↔ HomeKit Bridge（host 网络） ↔ 飞牛 NAS Home Assistant
```

- **开机**：WoL 魔术包唤醒有线网卡
- **在线状态检测**：ICMP Ping 探测笔记本局域网固定 IP
- **关机**：单用途受限 SSH 公钥 → 通过 `wscript.exe` 无闪窗拉起 WPF 倒计时取消弹窗（15 秒，默认焦点在「取消关机」，无人登录自动兜底关机）
- **取消关机秒同步**：点击「取消关机」/ 按 `Esc` / 点 `×` → 直连调用 HA 本地 Webhook → `python_script` 强制产生 `off → 300ms → on` 状态跳变，1 秒内让 Apple「家庭」开关从「关」跳回「开」

---

## 快速开始：占位符说明

| 占位符 | 含义 | 示例 / 获取方式 |
| --- | --- | --- |
| `<NAS_IP>` | 飞牛 NAS 局域网 IP | 如 `192.168.110.71` |
| `<PC_IP>` | Windows 笔记本固定局域网 IP | 如 `192.168.110.76` |
| `<PC_MAC>` | 有线网卡 MAC 地址 | 如 `00:2B:67:9D:F2:EB` |
| `<SUBNET_BROADCAST>` | 子网定向广播地址 | 如 `192.168.110.255` |
| `<WINDOWS_USERNAME>` | Windows 实际登录用户名 | 在 PowerShell 执行 `echo $env:USERNAME` 获取（不是计算机名） |
| `<PUB_KEY>` | 下方生成的 SSH 公钥内容 | `ha_wol_ed25519.pub`（`ssh-ed25519 AAAA...`） |
| `<WEBHOOK_ID>` | 自定义随机字符串 | 用于本地取消关机状态同步 |

---

## 文字版实操教程

### Part 1：Windows 端基础设置（ThinkPad E14 Gen 2 / Win11）

1. **BIOS 设置**：
   - `Config → Network`：`Wake On LAN = AC Only`、`UEFI IPv4/IPv6 Network Stack = Disabled`（跳过 PXE 黑屏等待）
   - `Startup → Network Boot`：设为 `Windows Boot Manager`
   - 按 `F10` 保存
2. **关闭快速启动**：
   - 控制面板 → 电源选项 → 选择电源按钮的功能 → 取消勾选「启用快速启动」
3. **有线网卡（`Realtek PCIe GbE Family Controller`）**：
   - 电源管理：3 项全部勾选
   - 高级：开启 `Shutdown Wake-On-Lan` 与 `Wake on Magic Packet`，关闭 `Energy-Efficient Ethernet` 与 `Green Ethernet`
4. **防火墙**：
   - 启用入站规则 `文件和打印机共享(回显请求 - ICMPv4-In)`（注意匹配实际网络类型：专用/公用）
5. **记录参数并确认网口灯**：
   - 记录固定 IPv4、有线 MAC、子网广播地址、Windows 登录用户名（`$env:USERNAME` 获取，不是计算机名）
   - 关机插电插网线，确认路由器网口指示灯常亮或慢闪

### Part 2：生成 SSH 密钥 + 部署 Windows 关机弹窗

#### 1) 生成专用 SSH 密钥（在 Mac / Linux / Windows 终端执行）

```bash
ssh-keygen -t ed25519 -N "" -C "homeassistant-wol" -f ha_wol_ed25519
cat ha_wol_ed25519.pub
```

- 将私钥 `ha_wol_ed25519` 上传到飞牛 NAS 的 Home Assistant 配置目录：`/vol1/@appshare/Home-Assistant/config/.ssh/ha_wol_ed25519`
- 将公钥 `ha_wol_ed25519.pub` 内容填入下方脚本的 `<PUB_KEY>`

#### 2) Windows 11 一键部署 OpenSSH + 防误触 Win11 弹窗（管理员 PowerShell）

*(独立脚本文件见 [`scripts/deploy-win11-ssh-popup.ps1`](scripts/deploy-win11-ssh-popup.ps1)；若 `Add-WindowsCapability` 因网络失败，可先执行 `winget install --id Microsoft.OpenSSH.Preview -e` 再运行本脚本。)*

```powershell
# === 请先填写以下 4 个参数 ===
$nasIp     = "<NAS_IP>"
$winUser   = "<WINDOWS_USERNAME>"
$pubKey    = "<PUB_KEY>"
$webhookId = "<WEBHOOK_ID>"

# 1. 安装并启动 OpenSSH Server，防火墙 22 端口仅放行 NAS IP
$cap = Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
if ($cap.State -ne 'Installed') {
  Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
}
Start-Service sshd
Set-Service -Name sshd -StartupType Automatic
Get-NetFirewallRule -Name "OpenSSH-HA-NAS" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -Name "OpenSSH-HA-NAS" -DisplayName "OpenSSH for Home Assistant" `
  -Enabled True -Direction Inbound -Protocol TCP -Action Allow `
  -LocalPort 22 -Profile Any -RemoteAddress $nasIp | Out-Null

# 2. 创建目录与文件路径
$dir        = "$env:ProgramData\ssh"
$promptFile = "$dir\ha_shutdown_prompt.ps1"
$vbsFile    = "$dir\ha_shutdown_launch.vbs"
$guardFile  = "$dir\ha_shutdown_guard.cmd"
$authFile   = "$dir\administrators_authorized_keys"
New-Item -ItemType Directory -Path $dir -Force | Out-Null

# 3. 写入 Windows 11 Fluent 风格 WPF 15 秒倒计时弹窗脚本
$promptCode = @"
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

`$createdNew = `$false
`$mutex = New-Object System.Threading.Mutex(`$true, "Global\HA_Shutdown_Prompt_Mutex", [ref]`$createdNew)
if (-not `$createdNew) { exit 0 }

`$webhookUrl = "http://${nasIp}:8123/api/webhook/${webhookId}"
`$totalSeconds = 15

function Sync-HAStatus {
  try {
    `$req = [System.Net.HttpWebRequest]::Create(`$webhookUrl)
    `$req.Method = "POST"
    `$req.ContentLength = 0
    `$req.Timeout = 3000
    `$req.Proxy = `$null
    `$resp = `$req.GetResponse()
    `$resp.Close()
  } catch {}
}

[xml]`$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Windows 关机确认" Width="456" SizeToContent="Height"
        WindowStartupLocation="CenterScreen" WindowStyle="None"
        AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="True" ResizeMode="NoResize"
        FontFamily="Microsoft YaHei UI">
  <Window.Resources>
    <Style x:Key="Win11PrimaryButton" TargetType="Button">
      <Setter Property="Foreground" Value="#000000"/>
      <Setter Property="Background" Value="#60CDFF"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="border" Background="{TemplateBinding Background}" CornerRadius="5" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="border" Property="Background" Value="#7BD6FF"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="border" Property="Background" Value="#48B8EC"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="border" Property="BorderBrush" Value="#FFFFFF"/>
                <Setter TargetName="border" Property="BorderThickness" Value="1.5"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Win11SecondaryButton" TargetType="Button">
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="Background" Value="#323236"/>
      <Setter Property="BorderBrush" Value="#4A4A50"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="border" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="5" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="border" Property="Background" Value="#3E3E44"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="border" Property="Background" Value="#2A2A2E"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Win11CloseButton" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#A0A0AA"/>
      <Setter Property="Width" Value="30"/>
      <Setter Property="Height" Value="30"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="border" Background="{TemplateBinding Background}" CornerRadius="5">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="border" Property="Background" Value="#C42B1C"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="18">
    <Border x:Name="Card" Background="#242428" BorderBrush="#3D3D44" BorderThickness="1" CornerRadius="12">
      <Border.Effect>
        <DropShadowEffect BlurRadius="24" ShadowDepth="6" Direction="270" Opacity="0.55" Color="#000000"/>
      </Border.Effect>
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <Grid Grid.Row="0" Margin="24,20,16,22">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
          <Grid Grid.Row="0">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Border Grid.Column="0" Width="44" Height="44" CornerRadius="22" Background="#1F3A4D" BorderBrush="#2E5B7A" BorderThickness="1" VerticalAlignment="Top" Margin="0,2,16,0">
              <Viewbox Width="20" Height="20">
                <Canvas Width="24" Height="24">
                  <Line X1="12" Y1="2.5" X2="12" Y2="11.5" Stroke="#60CDFF" StrokeThickness="2.2" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                  <Path Data="M 16.95,6.05 A 8,8 0 1 1 7.05,6.05" Stroke="#60CDFF" StrokeThickness="2.2" Fill="Transparent" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                </Canvas>
              </Viewbox>
            </Border>
            <StackPanel Grid.Column="1" VerticalAlignment="Center" Margin="0,0,8,0">
              <TextBlock Text="即将关闭 Windows" Foreground="#FFFFFF" FontSize="17" FontWeight="SemiBold"/>
              <TextBlock x:Name="CountdownText" Text="收到关机指令，15 秒后自动关机" Foreground="#E4E4EA" FontSize="13" Margin="0,5,0,0"/>
              <TextBlock Text="误触 Siri 可点击「取消关机」或按 Esc 继续使用" Foreground="#9A9AA4" FontSize="12" Margin="0,4,0,0"/>
            </StackPanel>
            <Button x:Name="CloseBtn" Grid.Column="2" Style="{StaticResource Win11CloseButton}" VerticalAlignment="Top" Margin="0,-6,0,0" ToolTip="取消关机">
              <Path Data="M 1,1 L 9,9 M 9,1 L 1,9" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.3" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Width="10" Height="10"/>
            </Button>
          </Grid>
          <Border x:Name="ProgressTrack" Grid.Row="1" Height="4" CornerRadius="2" Background="#3A3A40" Margin="0,18,8,0" ClipToBounds="True">
            <Border x:Name="ProgressFill" Height="4" CornerRadius="2" Background="#60CDFF" HorizontalAlignment="Left" Width="370"/>
          </Border>
        </Grid>
        <Border Grid.Row="1" Background="#1B1B1F" BorderBrush="#33333A" BorderThickness="0,1,0,0" CornerRadius="0,0,12,12" Padding="24,14,24,14">
          <Grid>
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="10"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Button x:Name="CancelBtn" Grid.Column="0" Style="{StaticResource Win11PrimaryButton}" Content="取消关机 (Esc)" IsDefault="True" IsCancel="True"/>
            <Button x:Name="NowBtn" Grid.Column="2" Style="{StaticResource Win11SecondaryButton}" Content="立即关机"/>
          </Grid>
        </Border>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

try {
  `$reader = New-Object System.Xml.XmlNodeReader(`$xaml)
  `$window = [Windows.Markup.XamlReader]::Load(`$reader)
  `$countdownText = `$window.FindName("CountdownText")
  `$progressTrack = `$window.FindName("ProgressTrack")
  `$progressFill  = `$window.FindName("ProgressFill")
  `$cancelBtn     = `$window.FindName("CancelBtn")
  `$nowBtn        = `$window.FindName("NowBtn")
  `$closeBtn      = `$window.FindName("CloseBtn")
  `$card          = `$window.FindName("Card")

  `$script:shuttingDown = `$false
  `$script:synced = `$false
  `$script:lastShownSec = `$totalSeconds
  `$script:endTime = [DateTime]::UtcNow.AddSeconds(`$totalSeconds)

  `$timer = New-Object System.Windows.Threading.DispatcherTimer
  `$timer.Interval = [TimeSpan]::FromMilliseconds(80)

  `$doCancel = {
    `$timer.Stop()
    Start-Process shutdown.exe -ArgumentList "/a" -WindowStyle Hidden -ErrorAction SilentlyContinue
    if (-not `$script:synced) { `$script:synced = `$true; Sync-HAStatus }
    `$window.Close()
  }
  `$doShutdown = {
    `$script:shuttingDown = `$true
    `$timer.Stop()
    `$window.Close()
    Start-Process shutdown.exe -ArgumentList "/s /t 0" -WindowStyle Hidden
  }

  `$timer.Add_Tick({
    `$remain = (`$script:endTime - [DateTime]::UtcNow).TotalSeconds
    if (`$remain -le 0) { `$progressFill.Width = 0; & `$doShutdown; return }
    `$trackW = `$progressTrack.ActualWidth
    if (`$trackW -le 0) { `$trackW = 370 }
    `$progressFill.Width = [Math]::Max(0, `$trackW * (`$remain / `$totalSeconds))
    `$sec = [Math]::Ceiling(`$remain)
    if (`$sec -ne `$script:lastShownSec) {
      `$script:lastShownSec = `$sec
      `$countdownText.Text = "收到关机指令，`$sec 秒后自动关机"
    }
  })

  `$cancelBtn.Add_Click(`$doCancel)
  `$closeBtn.Add_Click(`$doCancel)
  `$nowBtn.Add_Click(`$doShutdown)
  `$card.Add_MouseLeftButtonDown({ if (`$_.ButtonState -eq "Pressed") { `$window.DragMove() } })
  `$window.Add_Loaded({ `$progressFill.Width = `$progressTrack.ActualWidth; `$cancelBtn.Focus() | Out-Null; `$timer.Start() })
  `$window.Add_Closing({
    `$timer.Stop()
    if (-not `$script:shuttingDown -and -not `$script:synced) {
      `$script:synced = `$true
      Start-Process shutdown.exe -ArgumentList "/a" -WindowStyle Hidden -ErrorAction SilentlyContinue
      Sync-HAStatus
    }
  })
  [void]`$window.ShowDialog()
} finally {
  `$mutex.ReleaseMutex()
  `$mutex.Dispose()
}
"@
[System.IO.File]::WriteAllText($promptFile, $promptCode, (New-Object System.Text.UTF8Encoding($true)))

# 4. 创建无黑框 VBScript 启动器（彻底消除左上角闪窗）
$vbsCode = 'CreateObject("WScript.Shell").Run "powershell.exe -STA -NoProfile -NonInteractive -ExecutionPolicy Bypass -File ""C:\ProgramData\ssh\ha_shutdown_prompt.ps1""", 0, False'
[System.IO.File]::WriteAllText($vbsFile, $vbsCode, [System.Text.Encoding]::ASCII)

# 5. 创建 SSH 入口脚本（有桌面会话弹弹窗，无人登录 15 秒兜底关机）
$guardCode = @'
@echo off
tasklist /FI "IMAGENAME eq explorer.exe" 2>nul | find /I "explorer.exe" >nul
if %ERRORLEVEL%==0 (
  schtasks.exe /run /tn "HA_Shutdown_Prompt" >nul 2>&1 || shutdown.exe /s /t 15
) else (
  shutdown.exe /s /t 15
)
'@
[System.IO.File]::WriteAllText($guardFile, $guardCode, [System.Text.Encoding]::ASCII)

# 6. 注册交互计划任务（兼容电池模式）
$action    = New-ScheduledTaskAction -Execute "wscript.exe" -Argument "//B //Nologo `"$vbsFile`""
$principal = New-ScheduledTaskPrincipal -UserId $winUser -LogonType Interactive -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
Register-ScheduledTask -TaskName "HA_Shutdown_Prompt" -Action $action -Principal $principal -Settings $settings -Force | Out-Null

# 7. 写入单用途受限公钥（UTF-8 无 BOM + 通用 SID 权限）
$keyLine = "from=`"$nasIp`",command=`"C:\\ProgramData\\ssh\\ha_shutdown_guard.cmd`",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty $pubKey"
[System.IO.File]::WriteAllText($authFile, ($keyLine + "`n"), [System.Text.UTF8Encoding]::new($false))
foreach ($f in @($authFile, $promptFile, $vbsFile, $guardFile)) {
  icacls.exe $f /inheritance:r /grant "*S-1-5-32-544:F" /grant "*S-1-5-18:F" | Out-Null
}
Restart-Service sshd

Write-Host "部署完成！预览弹窗：schtasks.exe /run /tn HA_Shutdown_Prompt" -ForegroundColor Green
Write-Host "请核对你的登录用户名: $env:USERNAME" -ForegroundColor Yellow
```

### Part 3：飞牛 NAS Home Assistant 配置

前置条件：NAS 与笔记本同网段，HA 容器为 `host` 网络模式，修改配置前先 `.bak` 备份；私钥放在 `/config/.ssh/ha_wol_ed25519`（执行时复制到 `/tmp` 并 `chmod 600` 避开 NAS ACL 权限问题）。

#### 1) `/config/configuration.yaml`（[`homeassistant/configuration.yaml`](homeassistant/configuration.yaml)）

```yaml
shell_command:
  thinkpad_e14_shutdown: >-
    sh -c 'cp /config/.ssh/ha_wol_ed25519 /tmp/ha_wol_ed25519 && chmod 600 /tmp/ha_wol_ed25519 && ssh -i /tmp/ha_wol_ed25519 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=5 <WINDOWS_USERNAME>@<PC_IP> "shutdown.exe /s /t 5"'

wake_on_lan:

python_script:

switch:
  - platform: wake_on_lan
    name: "ThinkPad E14"
    mac: "<PC_MAC>"
    host: "<PC_IP>"
    broadcast_address: "<SUBNET_BROADCAST>"
    turn_off:
      action: shell_command.thinkpad_e14_shutdown
```

#### 2) `/config/python_scripts/set_switch_state.py`（[`homeassistant/python_scripts/set_switch_state.py`](homeassistant/python_scripts/set_switch_state.py)）

```python
entity_id = data.get("entity_id")
state = data.get("state")
if entity_id and state in ("on", "off"):
    cur = hass.states.get(entity_id)
    if cur is not None:
        hass.states.set(entity_id, state, cur.attributes.copy())
```

#### 3) `/config/automations.yaml`（[`homeassistant/automations.yaml`](homeassistant/automations.yaml)）

```yaml
- id: "thinkpad_e14_cancel_refresh"
  alias: "ThinkPad E14 取消关机状态同步"
  description: "Windows 点击取消关机时强制产生 off->on 状态事件，立即同步 Apple 家庭"
  mode: single
  triggers:
    - trigger: webhook
      webhook_id: "<WEBHOOK_ID>"
      allowed_methods:
        - POST
      local_only: true
  conditions: []
  actions:
    - action: python_script.set_switch_state
      data:
        entity_id: switch.thinkpad_e14
        state: "off"
    - delay:
        milliseconds: 300
    - action: python_script.set_switch_state
      data:
        entity_id: switch.thinkpad_e14
        state: "on"
```

在 Home Assistant「工具 → YAML → 检查配置」通过后重启容器。

### Part 4：Apple「家庭」终验

1. 复用现有 HomeKit Bridge（过滤器含 `switch`）
2. 在「家庭」里移到对应房间并重命名为 `Windows`（不改实体 ID 就能一直保留名字和房间）
3. 依次验证：喊“打开 Windows”开机 → 喊“关闭 Windows”弹窗取消 1 秒回弹 → 无人操作 15 秒自动关机

---

## 如果你想使用 AI Agent 去完成任务，请使用以下提示词

```text
请作为我的家庭实验室部署助手，帮我一步步完成「利用飞牛 NAS Home Assistant + Wake-on-LAN + 受限单用途 SSH + Win11 倒计时取消弹窗，实现 Siri 开关 Windows 笔记本」的全流程配置。

执行要求：
1. 先向我一次性收集以下 7 个占位符参数（不要编造任何真实密钥或 IP）：
   - <NAS_IP>：飞牛 NAS 局域网 IP
   - <PC_IP>：Windows 笔记本固定局域网 IP
   - <PC_MAC>：有线网卡 MAC 地址
   - <SUBNET_BROADCAST>：子网定向广播地址
   - <WINDOWS_USERNAME>：Windows 实际登录用户名（提醒我用 echo $env:USERNAME 获取，不是计算机名）
   - <WEBHOOK_ID>：自定义随机字符串（提醒我妥善保管，不要公开）
   - <PUB_KEY>：下一步生成后再填入
2. 给出需要我手动完成的 Windows 基础设置清单（BIOS 开启 Wake On LAN = AC Only、禁用 UEFI IPv4/IPv6 Network Stack、Startup 保持 Windows Boot Manager、F10 保存；关闭快速启动；Realtek 有线网卡电源管理 3 项全勾、开启 Shutdown Wake-On-Lan 与 Wake on Magic Packet、关闭 EEE 与 Green Ethernet；防火墙放行 ICMPv4-In 入站规则；关机插电插网线确认网口指示灯常亮/慢闪）。
3. 指导我生成 ed25519 专用 SSH 密钥（ha_wol_ed25519），把私钥放到 /vol1/@appshare/Home-Assistant/config/.ssh/ha_wol_ed25519，并读取公钥填入 <PUB_KEY>。
4. 生成完整脱敏的 Windows 管理员 PowerShell 部署脚本：安装启动 OpenSSH Server、防火墙 22 端口仅放行 <NAS_IP>、写入 Win11 Fluent 风格 WPF 15 秒倒计时弹窗（默认焦点在「取消关机」，取消/Esc/× 均回调本地 Webhook）、VBScript 无闪窗启动器、无人登录 15 秒兜底关机脚本、兼容电池模式的计划任务，以及单用途受限公钥（from=<NAS_IP>、command 锁定、禁用端口转发与 pty）和通用 SID icacls 权限。
5. 修改飞牛 NAS Home Assistant 配置前先创建 .bak 备份；在 configuration.yaml 配置 shell_command（执行时先将私钥复制到 /tmp 并 chmod 600 避开 NAS ACL 权限问题）、wake_on_lan、python_script 与 switch；创建 /config/python_scripts/set_switch_state.py；在 /config/automations.yaml 配置仅允许本地 POST 的 Webhook 自动化（强制执行 off → 300ms → on 状态跳变以秒级同步 Apple「家庭」）。
6. 指导我通过 HA「工具 → YAML → 检查配置」并重启容器，复用含 switch 的 HomeKit Bridge，在 Apple「家庭」重命名为 Windows（不改实体 ID），最后完成三连验：开机唤醒、取消关机 1 秒回弹、无人操作 15 秒自动关机。
7. 全程只讲必要且已验证通过的步骤，不引入无关排错弯路，不上传或暴露任何私钥与 Webhook ID。
```
