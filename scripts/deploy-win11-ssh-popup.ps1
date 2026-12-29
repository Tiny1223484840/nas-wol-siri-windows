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
