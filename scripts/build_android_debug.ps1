$ErrorActionPreference = "Stop"

$env:JAVA_HOME = "E:\CodexTools\jdk\jdk-21.0.11+10"
$env:ANDROID_HOME = "E:\CodexTools\android-sdk"
$env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
$env:Path = "$env:JAVA_HOME\bin;$env:ANDROID_HOME\cmdline-tools\latest\bin;$env:ANDROID_HOME\platform-tools;$env:Path"
# 直连 pub.dev 常卡住，固定走国内镜像
$env:PUB_HOSTED_URL = "https://pub.flutter-io.cn"
$env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn"

# 与 pubspec.yaml 的 version 保持一致
$versionName = "1.0.0"
$buildNumber = "4023"
$appPlatform = "android"
$apiBaseUrl = "https://3000-agre53rsiolqpyccgpldpfls7q.instabox.tech"

$root = Split-Path -Parent $PSScriptRoot
Set-Location "$root\mobile_app"

$dartDefines = @(
  "--dart-define=API_BASE_URL=$apiBaseUrl",
  "--dart-define=APP_VERSION_NAME=$versionName",
  "--dart-define=APP_BUILD_NUMBER=$buildNumber",
  "--dart-define=APP_PLATFORM=$appPlatform"
)

$previousPreference = $ErrorActionPreference
$ErrorActionPreference = "Continue"
& flutter build apk --debug @dartDefines
$buildExit = $LASTEXITCODE
$ErrorActionPreference = $previousPreference
if ($buildExit -ne 0) {
  throw "flutter build apk --debug failed with exit code $buildExit"
}
