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
    registerPlugin(LiveUpdatePlugin.class);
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

# Live-Update: neue index.html von GitHub Pages laden und ohne neue APK verwenden.
# Startet eine neue Version nicht sauber (kein ok() vom JavaScript), wird beim nächsten Start automatisch die eingebaute Version genommen.
cat > android/app/src/main/java/de/geld/app/LiveUpdatePlugin.java <<'JAVA'
package de.geld.app;

import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;

@CapacitorPlugin(name = "LiveUpdate")
public class LiveUpdatePlugin extends Plugin {
  // Version des Android-Teils. Muss zu NATV in der index.html passen.
  static final int NAT = 2;

  private SharedPreferences up() { return getContext().getSharedPreferences("geld_update", Context.MODE_PRIVATE); }
  private SharedPreferences cap() {
    return getContext().getSharedPreferences(com.getcapacitor.plugin.WebView.WEBVIEW_PREFS_NAME, Context.MODE_PRIVATE);
  }

  @Override
  public void load() {
    if (up().getBoolean("pending", false)) {
      up().edit().putBoolean("pending", false).putInt("v", 0).commit();
      cap().edit().putString(com.getcapacitor.plugin.WebView.CAP_SERVER_PATH, "").commit();
      try { getBridge().setServerAssetPath("public"); } catch (Exception ignored) {}
    }
  }

  private static void del(File f) {
    File[] c = f.listFiles();
    if (c != null) for (File x : c) del(x);
    f.delete();
  }

  @PluginMethod
  public void info(PluginCall call) {
    JSObject o = new JSObject();
    o.put("nat", NAT);
    o.put("live", up().getInt("v", 0));
    call.resolve(o);
  }

  @PluginMethod
  public void ok(PluginCall call) {
    up().edit().putBoolean("pending", false).apply();
    String curPath = cap().getString(com.getcapacitor.plugin.WebView.CAP_SERVER_PATH, "");
    File[] fs = new File(getContext().getFilesDir(), "live").listFiles();
    if (fs != null) for (File f : fs) if (curPath == null || !f.getAbsolutePath().equals(curPath)) del(f);
    call.resolve();
  }

  @PluginMethod
  public void get(PluginCall call) {
    final String url = call.getString("url");
    new Thread(() -> {
      try {
        HttpURLConnection h = (HttpURLConnection) new URL(url).openConnection();
        h.setConnectTimeout(10000);
        h.setReadTimeout(30000);
        h.setUseCaches(false);
        h.setRequestProperty("Cache-Control", "no-cache");
        int code = h.getResponseCode();
        if (code != 200) { call.reject("HTTP " + code); return; }
        InputStream in = h.getInputStream();
        ByteArrayOutputStream b = new ByteArrayOutputStream();
        byte[] buf = new byte[16384];
        int n;
        while ((n = in.read(buf)) > 0) b.write(buf, 0, n);
        in.close();
        JSObject o = new JSObject();
        o.put("data", b.toString("UTF-8"));
        call.resolve(o);
      } catch (Exception e) {
        call.reject(String.valueOf(e.getMessage()));
      }
    }).start();
  }

  @PluginMethod
  public void install(PluginCall call) {
    String html = call.getString("html");
    Integer v = call.getInt("v", 0);
    if (html == null || !html.contains("const APPV=") || !html.contains("</html>")) { call.reject("invalid"); return; }
    try {
      final File d = new File(new File(getContext().getFilesDir(), "live"), "v" + v);
      d.mkdirs();
      FileOutputStream o = new FileOutputStream(new File(d, "index.html"));
      o.write(html.getBytes("UTF-8"));
      o.close();
      up().edit().putBoolean("pending", true).putInt("v", v).commit();
      cap().edit().putString(com.getcapacitor.plugin.WebView.CAP_SERVER_PATH, d.getAbsolutePath()).commit();
      call.resolve();
      getBridge().executeOnMainThread(() -> getBridge().setServerBasePath(d.getAbsolutePath()));
    } catch (Exception e) {
      call.reject(String.valueOf(e.getMessage()));
    }
  }

  @PluginMethod
  public void reset(PluginCall call) {
    up().edit().putBoolean("pending", false).putInt("v", 0).commit();
    cap().edit().putString(com.getcapacitor.plugin.WebView.CAP_SERVER_PATH, "").commit();
    call.resolve();
    getBridge().executeOnMainThread(() -> getBridge().setServerAssetPath("public"));
  }

  @PluginMethod
  public void open(PluginCall call) {
    try {
      Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse(call.getString("url")));
      i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
      getContext().startActivity(i);
      call.resolve();
    } catch (Exception e) {
      call.reject(String.valueOf(e.getMessage()));
    }
  }
}
JAVA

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
