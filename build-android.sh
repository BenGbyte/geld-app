#!/bin/bash
set -e
mkdir -p www && cp index.html www/index.html
npm install
npx cap add android

# Vollbild: Status- und Navigationsleiste ausblenden (Wischen vom Rand zeigt sie kurz)
mkdir -p android/app/src/main/java/de/geld/app
cat > android/app/src/main/java/de/geld/app/MainActivity.java <<'JAVA'
package de.geld.app;

import android.os.Build;
import android.os.Bundle;
import android.view.WindowManager;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import com.getcapacitor.BridgeActivity;

public class MainActivity extends BridgeActivity {
  @Override
  public void onCreate(Bundle savedInstanceState) {
    registerPlugin(AppLockPlugin.class);
    super.onCreate(savedInstanceState);
    if (Build.VERSION.SDK_INT >= 28) {
      getWindow().getAttributes().layoutInDisplayCutoutMode =
          WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
    }
    hideBars();
  }

  @Override
  public void onWindowFocusChanged(boolean hasFocus) {
    super.onWindowFocusChanged(hasFocus);
    if (hasFocus) hideBars();
  }

  private void hideBars() {
    WindowInsetsControllerCompat c =
        WindowCompat.getInsetsController(getWindow(), getWindow().getDecorView());
    c.setSystemBarsBehavior(WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
    c.hide(WindowInsetsCompat.Type.systemBars());
  }
}
JAVA

# App-Sperre: kleines eigenes Plugin, das die Displaysperre des Handys abfragt (Fingerabdruck, Gesicht, PIN, Muster)
cat > android/app/src/main/java/de/geld/app/AppLockPlugin.java <<'JAVA'
package de.geld.app;

import androidx.biometric.BiometricManager;
import androidx.biometric.BiometricPrompt;
import androidx.core.content.ContextCompat;
import androidx.fragment.app.FragmentActivity;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

@CapacitorPlugin(name = "AppLock")
public class AppLockPlugin extends Plugin {
  private static final int AUTH =
      BiometricManager.Authenticators.BIOMETRIC_WEAK | BiometricManager.Authenticators.DEVICE_CREDENTIAL;

  @PluginMethod
  public void available(PluginCall call) {
    int r = BiometricManager.from(getContext()).canAuthenticate(AUTH);
    JSObject o = new JSObject();
    o.put("available", r == BiometricManager.BIOMETRIC_SUCCESS);
    o.put("code", r);
    call.resolve(o);
  }

  @PluginMethod
  public void authenticate(PluginCall call) {
    final String title = call.getString("title", "Geld entsperren");
    getActivity().runOnUiThread(() -> {
      try {
        BiometricPrompt p = new BiometricPrompt(
            (FragmentActivity) getActivity(),
            ContextCompat.getMainExecutor(getContext()),
            new BiometricPrompt.AuthenticationCallback() {
              @Override
              public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult result) {
                call.resolve();
              }
              @Override
              public void onAuthenticationError(int code, CharSequence msg) {
                call.reject(String.valueOf(msg), String.valueOf(code));
              }
            });
        p.authenticate(new BiometricPrompt.PromptInfo.Builder()
            .setTitle(title)
            .setSubtitle("Fingerabdruck, Gesicht oder Displaysperre")
            .setAllowedAuthenticators(AUTH)
            .build());
      } catch (Exception e) {
        call.reject(String.valueOf(e.getMessage()));
      }
    });
  }
}
JAVA
printf '\ndependencies {\n    implementation "androidx.biometric:biometric:1.1.0"\n}\n' >> android/app/build.gradle

# App-Symbol: Euro statt Capacitor-Standardsymbol (Dateien icon-*.png liegen neben diesem Skript)
if [ -f icon-fg.png ] && [ -f icon-bg.png ] && [ -f icon-legacy.png ]; then
  R=android/app/src/main/res
  find "$R" -name 'ic_launcher.png' -delete
  find "$R" -name 'ic_launcher_round.png' -delete
  mkdir -p "$R/mipmap-xxxhdpi" "$R/mipmap-anydpi-v26"
  cp icon-fg.png "$R/mipmap-xxxhdpi/ic_geld_fg.png"
  cp icon-bg.png "$R/mipmap-xxxhdpi/ic_geld_bg.png"
  cp icon-legacy.png "$R/mipmap-xxxhdpi/ic_launcher.png"
  cp icon-legacy.png "$R/mipmap-xxxhdpi/ic_launcher_round.png"
  cat > "$R/mipmap-anydpi-v26/ic_launcher.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_geld_bg"/>
    <foreground android:drawable="@mipmap/ic_geld_fg"/>
</adaptive-icon>
XML
  cp "$R/mipmap-anydpi-v26/ic_launcher.xml" "$R/mipmap-anydpi-v26/ic_launcher_round.xml"
fi

# Vibration erlauben
sed -i 's#</manifest>#    <uses-permission android:name="android.permission.VIBRATE" />\n</manifest>#' android/app/src/main/AndroidManifest.xml

# Fester Signaturschlüssel: Nur so kann eine neue APK die installierte App aktualisieren (ohne Löschen).
# Der Schlüssel kommt aus dem GitHub-Secret GELD_KEYSTORE (Base64-Text).
if [ -n "$GELD_KEYSTORE" ]; then
  echo "$GELD_KEYSTORE" | tr -d ' \r\n' | base64 -d > android/app/geld.keystore
  cat >> android/app/build.gradle <<'GRADLE'

android {
    signingConfigs {
        geld {
            storeFile file("geld.keystore")
            storePassword "android"
            keyAlias "androiddebugkey"
            keyPassword "android"
        }
    }
    buildTypes {
        debug { signingConfig signingConfigs.geld }
        release { signingConfig signingConfigs.geld }
    }
}
GRADLE
  echo "Signatur: fester Schlüssel aus dem Secret GELD_KEYSTORE"
else
  echo "::warning::Secret GELD_KEYSTORE fehlt – die APK bekommt einen zufälligen Schlüssel und kann die installierte App nicht aktualisieren."
fi

# Versionsnummer steigt mit jedem Build, damit Android die neue APK als Update erkennt
N=${GITHUB_RUN_NUMBER:-1}
sed -i -E "s/versionCode [0-9]+/versionCode $N/; s/versionName \"[^\"]*\"/versionName \"1.$N\"/" android/app/build.gradle

npx cap sync android
cd android
chmod +x gradlew
if [ -n "$GELD_KEYSTORE" ]; then ./gradlew assembleRelease; else ./gradlew assembleDebug; fi
cd ..
mkdir -p out
if [ -n "$GELD_KEYSTORE" ]; then
  cp android/app/build/outputs/apk/release/app-release.apk out/geld-app.apk
else
  cp android/app/build/outputs/apk/debug/app-debug.apk out/geld-app.apk
fi
ls -la out
