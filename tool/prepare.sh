#!/usr/bin/env bash
# Genera le cartelle di piattaforma mancanti e applica le personalizzazioni.
# Uso: bash tool/prepare.sh android|windows|macos
set -euo pipefail
PLATFORM="$1"

flutter --version
# "flutter create" non sovrascrive i file già presenti (manifest, MainActivity, entitlements).
flutter create --org com.sirjoe --project-name sirjoe_player --platforms="$PLATFORM" .
rm -rf test

case "$PLATFORM" in
  windows)
    sed -i 's/window.Create(L"sirjoe_player"/window.Create(L"SirJoe Player"/' windows/runner/main.cpp
    sed -i 's/Win32Window::Size size(1280, 720);/Win32Window::Size size(1100, 800);/' windows/runner/main.cpp
    ;;
  macos)
    sed -i '' 's/^PRODUCT_NAME = .*/PRODUCT_NAME = SirJoe Player/' macos/Runner/Configs/AppInfo.xcconfig
    PL=macos/Runner/Info.plist
    /usr/libexec/PlistBuddy -c "Add :NSBluetoothAlwaysUsageDescription string 'SirJoe Player usa il Bluetooth per collegarsi alle tue cuffie o casse.'" "$PL" || true
    /usr/libexec/PlistBuddy -c "Add :NSBluetoothPeripheralUsageDescription string 'SirJoe Player usa il Bluetooth per collegarsi alle tue cuffie o casse.'" "$PL" || true
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName 'SirJoe Player'" "$PL" 2>/dev/null || \
      /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string 'SirJoe Player'" "$PL"
    ;;
  android)
    # Il lettore QR richiede almeno Android 7 (API 24).
    sed -i 's/minSdk = flutter.minSdkVersion/minSdk = 24/' android/app/build.gradle.kts 2>/dev/null || true
    sed -i 's/minSdkVersion flutter.minSdkVersion/minSdkVersion 24/' android/app/build.gradle 2>/dev/null || true
    # Firma fissa: la chiave arriva dai Secrets (variabile SJP_KEYSTORE), cosi' ogni
    # nuova versione si installa sopra la precedente senza disinstallare.
    cat >> android/app/build.gradle.kts <<'FIRMA'

android {
    signingConfigs {
        getByName("debug") {
            val ks = System.getenv("SJP_KEYSTORE")
            if (ks != null && file(ks).exists()) {
                storeFile = file(ks)
                storePassword = "android"
                keyAlias = "androiddebugkey"
                keyPassword = "android"
            }
        }
    }
}
FIRMA
    # Alcuni plugin compilano con un SDK Android vecchio: si forza la versione 36.
    if [[ -f android/build.gradle.kts ]]; then
      cat >> android/build.gradle.kts <<'EOF'

subprojects {
    val forceSdk: Project.() -> Unit = {
        extensions.findByName("android")?.withGroovyBuilder { "compileSdkVersion"(36) }
    }
    if (state.executed) forceSdk() else afterEvaluate { forceSdk() }
}
EOF
    else
      cat >> android/build.gradle <<'EOF'

subprojects {
    def forceSdk = { p -> if (p.extensions.findByName("android") != null) { p.android.compileSdkVersion 36 } }
    if (project.state.executed) { forceSdk(project) } else { afterEvaluate { forceSdk(project) } }
}
EOF
    fi
    ;;
esac

flutter pub get
dart run flutter_launcher_icons || echo "Icone non generate (continuo)"
