$ErrorActionPreference = "Stop"

$env:JAVA_HOME = "E:\CodexTools\jdk\jdk-21.0.11+10"
$env:ANDROID_HOME = "E:\CodexTools\android-sdk"
$env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
$env:Path = "$env:JAVA_HOME\bin;$env:ANDROID_HOME\cmdline-tools\latest\bin;$env:ANDROID_HOME\platform-tools;$env:Path"
# 直连 pub.dev 常卡住，固定走国内镜像
$env:PUB_HOSTED_URL = "https://pub.flutter-io.cn"
$env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn"

# ---- 发版时只需改这里（必须与 mobile_app/pubspec.yaml 的 version 完全一致）----
# pubspec.yaml: version: 1.0.0+4023  ->  $versionName=1.0.0 / $buildNumber=4023
# 两者不一致会导致 /content/update 的 build 判断错误。
$versionName = "1.0.0"
$buildNumber = "4023"
$appPlatform = "android"
$apiBaseUrl = "https://3000-agre53rsiolqpyccgpldpfls7q.instabox.tech"
# ---------------------------------------------------------------------------

$root = Split-Path -Parent $PSScriptRoot
Set-Location "$root\mobile_app"

$dartDefines = @(
  "--dart-define=API_BASE_URL=$apiBaseUrl",
  "--dart-define=APP_VERSION_NAME=$versionName",
  "--dart-define=APP_BUILD_NUMBER=$buildNumber",
  "--dart-define=APP_PLATFORM=$appPlatform"
)

# Flutter 会把镜像提示写到 stderr；在 $ErrorActionPreference=Stop 且外层合并
# 输出流时，PowerShell 5.1 会把它当成 NativeCommandError 直接终止脚本。
# 这里临时降级，再用 $LASTEXITCODE 显式判定构建结果。
$previousPreference = $ErrorActionPreference
$ErrorActionPreference = "Continue"
& flutter build apk --release @dartDefines
$buildExit = $LASTEXITCODE
$ErrorActionPreference = $previousPreference
if ($buildExit -ne 0) {
  throw "flutter build apk --release failed with exit code $buildExit"
}

$apk = "$root\mobile_app\build\app\outputs\flutter-apk\app-release.apk"
$dest = "$root\outputs"
if (Test-Path $apk) {
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    Copy-Item $apk "$dest\zhandui-release.apk" -Force
    Write-Host "APK copied to $dest\zhandui-release.apk"
}
