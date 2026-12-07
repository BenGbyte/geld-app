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
    registerPlugin(WidgetDataPlugin.class);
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
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;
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
  static final int NAT = 4;

  private SharedPreferences up() { return getContext().getSharedPreferences("geld_update", Context.MODE_PRIVATE); }
  private SharedPreferences cap() {
    return getContext().getSharedPreferences(com.getcapacitor.plugin.WebView.WEBVIEW_PREFS_NAME, Context.MODE_PRIVATE);
  }

  @Override
  public void load() {
    try { del(new File(getContext().getCacheDir(), "upd")); } catch (Exception ignored) {}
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

  // ---- APK-Update direkt in der App: laden, prüfen, Android-Installationsdialog öffnen ----
  private File apkFile() { return new File(new File(getContext().getCacheDir(), "upd"), "geld-app.apk"); }

  private static long vcode(PackageInfo p) {
    return Build.VERSION.SDK_INT >= 28 ? p.getLongVersionCode() : p.versionCode;
  }

  @PluginMethod
  public void apk(PluginCall call) {
    final String url = call.getString("url");
    new Thread(() -> {
      try {
        File f = apkFile();
        f.getParentFile().mkdirs();
        HttpURLConnection h = (HttpURLConnection) new URL(url).openConnection();
        h.setInstanceFollowRedirects(true);
        h.setConnectTimeout(15000);
        h.setReadTimeout(60000);
        h.setUseCaches(false);
        int code = h.getResponseCode();
        if (code != 200) { call.reject("HTTP " + code); return; }
        long len = h.getContentLength();
        InputStream in = h.getInputStream();
        FileOutputStream out = new FileOutputStream(f);
        byte[] buf = new byte[65536];
        long done = 0; int n, last = -1;
        while ((n = in.read(buf)) > 0) {
          out.write(buf, 0, n);
          done += n;
          if (len > 0) {
            int p = (int) (done * 100 / len);
            if (p != last) { last = p; JSObject e = new JSObject(); e.put("p", p); notifyListeners("apkProgress", e); }
          }
        }
        out.close(); in.close();
        PackageManager pm = getContext().getPackageManager();
        PackageInfo neu = pm.getPackageArchiveInfo(f.getAbsolutePath(), 0);
        PackageInfo alt = pm.getPackageInfo(getContext().getPackageName(), 0);
        if (neu == null || !getContext().getPackageName().equals(neu.packageName)) { f.delete(); call.reject("invalid"); return; }
        if (vcode(neu) <= vcode(alt)) { f.delete(); call.reject("notnewer"); return; }
        startInstall(call);
      } catch (Exception e) {
        call.reject(String.valueOf(e.getMessage()));
      }
    }).start();
  }

  @PluginMethod
  public void apkInstall(PluginCall call) {
    if (!apkFile().exists()) { call.reject("nofile"); return; }
    startInstall(call);
  }

  private void startInstall(PluginCall call) {
    Context ctx = getContext();
    JSObject o = new JSObject();
    if (Build.VERSION.SDK_INT >= 26 && !ctx.getPackageManager().canRequestPackageInstalls()) {
      Intent s = new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + ctx.getPackageName()));
      s.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
      ctx.startActivity(s);
      o.put("state", "perm");
      call.resolve(o);
      return;
    }
    Uri u = ApkProvider.getUriForFile(ctx, ctx.getPackageName() + ".geldapk", apkFile());
    Intent i = new Intent(Intent.ACTION_VIEW);
    i.setDataAndType(u, "application/vnd.android.package-archive");
    i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
    ctx.startActivity(i);
    o.put("state", "started");
    call.resolve(o);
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

# Widget (Android): Größe frei veränderbar, zeigt Monatssumme, Knopf öffnet die Eingabe (geld://add).
# Die Daten schreibt die App über das Plugin WidgetData in SharedPreferences.
# Eigener FileProvider nur für die heruntergeladene Update-APK (keine Kollision mit Capacitors Provider)
cat > android/app/src/main/java/de/geld/app/ApkProvider.java <<'JAVA'
package de.geld.app;

public class ApkProvider extends androidx.core.content.FileProvider {}
JAVA
mkdir -p android/app/src/main/res/xml
cat > android/app/src/main/res/xml/geld_apk_paths.xml <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<paths>
    <cache-path name="upd" path="upd/" />
</paths>
XML

cat > android/app/src/main/java/de/geld/app/WidgetDataPlugin.java <<'JAVA'
package de.geld.app;

import android.content.Context;
import android.content.SharedPreferences;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

@CapacitorPlugin(name = "WidgetData")
public class WidgetDataPlugin extends Plugin {
  @PluginMethod
  public void set(PluginCall call) {
    SharedPreferences p = getContext().getSharedPreferences("geldwidget", Context.MODE_PRIVATE);
    p.edit()
        .putString("kind", call.getString("kind", "Ausgaben"))
        .putString("total", call.getString("total", ""))
        .putString("zero", call.getString("zero", ""))
        .putString("today", call.getString("today", ""))
        .putString("today0", call.getString("today0", ""))
        .putString("mkey", call.getString("mkey", ""))
        .putString("tdate", call.getString("tdate", ""))
        .putBoolean("showToday", Boolean.TRUE.equals(call.getBoolean("showToday", true)))
        .putBoolean("showBtn", Boolean.TRUE.equals(call.getBoolean("showBtn", true)))
        .apply();
    GeldWidget.updateAll(getContext());
    call.resolve(new JSObject());
  }
}
JAVA

cat > android/app/src/main/java/de/geld/app/GeldWidget.java <<'JAVA'
package de.geld.app;

import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.os.Bundle;
import android.util.TypedValue;
import android.view.View;
import android.widget.RemoteViews;

public class GeldWidget extends AppWidgetProvider {

  static void updateAll(Context ctx) {
    AppWidgetManager m = AppWidgetManager.getInstance(ctx);
    int[] ids = m.getAppWidgetIds(new ComponentName(ctx, GeldWidget.class));
    for (int id : ids) render(ctx, m, id, m.getAppWidgetOptions(id));
  }

  @Override
  public void onUpdate(Context ctx, AppWidgetManager m, int[] ids) {
    for (int id : ids) render(ctx, m, id, m.getAppWidgetOptions(id));
  }

  @Override
  public void onAppWidgetOptionsChanged(Context ctx, AppWidgetManager m, int id, Bundle opts) {
    render(ctx, m, id, opts);
  }

  static void render(Context ctx, AppWidgetManager m, int id, Bundle opts) {
    SharedPreferences p = ctx.getSharedPreferences("geldwidget", Context.MODE_PRIVATE);
    int w = opts == null ? 0 : opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH);
    int h = opts == null ? 0 : opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT);
    java.util.Date now = new java.util.Date();
    java.util.Locale de = java.util.Locale.GERMANY;
    String mk = new java.text.SimpleDateFormat("yyyy-MM", de).format(now);
    String td = new java.text.SimpleDateFormat("yyyy-MM-dd", de).format(now);
    String month = new java.text.SimpleDateFormat("LLLL", de).format(now);
    boolean monthOk = mk.equals(p.getString("mkey", ""));
    boolean dayOk = td.equals(p.getString("tdate", ""));
    boolean showToday = p.getBoolean("showToday", true);
    boolean showBtn = p.getBoolean("showBtn", true);

    RemoteViews v = new RemoteViews(ctx.getPackageName(), R.layout.widget_geld);
    v.setTextViewText(R.id.w_month, month + " \u00b7 " + p.getString("kind", "Ausgaben"));
    v.setTextViewText(R.id.w_total, monthOk ? p.getString("total", "-") : p.getString("zero", "-"));
    v.setTextViewText(R.id.w_today, dayOk ? p.getString("today", "") : p.getString("today0", ""));
    v.setTextViewTextSize(R.id.w_total, TypedValue.COMPLEX_UNIT_SP, w >= 250 ? 34 : w >= 180 ? 28 : 22);
    v.setViewVisibility(R.id.w_month, h >= 90 || !showBtn ? View.VISIBLE : View.GONE);
    v.setViewVisibility(R.id.w_today, showToday && (h >= 120 || (!showBtn && h >= 90)) ? View.VISIBLE : View.GONE);
    v.setViewVisibility(R.id.w_add, showBtn ? View.VISIBLE : View.GONE);

    Intent add = new Intent(ctx, MainActivity.class);
    add.setAction(Intent.ACTION_VIEW);
    add.setData(Uri.parse("geld://add"));
    add.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
    v.setOnClickPendingIntent(R.id.w_add,
        PendingIntent.getActivity(ctx, id, add, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));

    Intent open = ctx.getPackageManager().getLaunchIntentForPackage(ctx.getPackageName());
    if (open != null) {
      v.setOnClickPendingIntent(android.R.id.background,
          PendingIntent.getActivity(ctx, -id - 1, open, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
    }
    m.updateAppWidget(id, v);
  }
}
JAVA

R=android/app/src/main/res
mkdir -p "$R/layout" "$R/xml" "$R/drawable" "$R/values" "$R/values-night"
cat > "$R/layout/widget_geld.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@android:id/background"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:background="@drawable/widget_bg"
    android:orientation="vertical"
    android:padding="14dp">

    <TextView
        android:id="@+id/w_month"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:ellipsize="end"
        android:maxLines="1"
        android:textColor="@color/widget_sub"
        android:textSize="13sp" />

    <TextView
        android:id="@+id/w_total"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:ellipsize="end"
        android:maxLines="1"
        android:textColor="@color/widget_text"
        android:textSize="20sp"
        android:textStyle="bold" />

    <TextView
        android:id="@+id/w_today"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:ellipsize="end"
        android:maxLines="1"
        android:textColor="@color/widget_sub"
        android:textSize="13sp" />

    <View
        android:layout_width="match_parent"
        android:layout_height="0dp"
        android:layout_weight="1" />

    <TextView
        android:id="@+id/w_add"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:background="@drawable/widget_btn"
        android:gravity="center"
        android:paddingTop="9dp"
        android:paddingBottom="9dp"
        android:text="+ Ausgabe"
        android:textColor="#FFFFFFFF"
        android:textSize="14sp"
        android:textStyle="bold" />
</LinearLayout>
XML

cat > "$R/drawable/widget_bg.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#40FFFFFF" />
    <corners android:radius="24dp" />
    <stroke android:width="1dp" android:color="#59FFFFFF" />
</shape>
XML

cat > "$R/drawable/widget_btn.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="@color/widget_accent" />
    <corners android:radius="16dp" />
</shape>
XML

cat > "$R/values/widget_colors.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="widget_text">#FF1C1C1E</color>
    <color name="widget_sub">#B31C1C1E</color>
    <color name="widget_accent">#FFFF5B5B</color>
</resources>
XML

cat > "$R/values-night/widget_colors.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="widget_text">#FFFFFFFF</color>
    <color name="widget_sub">#B3FFFFFF</color>
    <color name="widget_accent">#FFFF5B5B</color>
</resources>
XML

cat > "$R/values/widget_strings.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="widget_desc">Monatsstand und Knopf f\u00fcr eine neue Ausgabe</string>
</resources>
XML

cat > "$R/xml/widget_info.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android"
    android:initialLayout="@layout/widget_geld"
    android:minWidth="110dp"
    android:minHeight="110dp"
    android:minResizeWidth="110dp"
    android:minResizeHeight="110dp"
    android:targetCellWidth="2"
    android:targetCellHeight="2"
    android:resizeMode="horizontal|vertical"
    android:updatePeriodMillis="3600000"
    android:previewLayout="@layout/widget_geld"
    android:description="@string/widget_desc"
    android:widgetCategory="home_screen" />
XML

# Widget im Manifest anmelden
python3 - <<'PY'
p='android/app/src/main/AndroidManifest.xml'
s=open(p,encoding='utf-8').read()
rcv='        <receiver android:name=".GeldWidget" android:exported="false">\n            <intent-filter>\n                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />\n            </intent-filter>\n            <meta-data android:name="android.appwidget.provider" android:resource="@xml/widget_info" />\n        </receiver>\n        <provider android:name=".ApkProvider" android:authorities="${applicationId}.geldapk" android:exported="false" android:grantUriPermissions="true">\n            <meta-data android:name="android.support.FILE_PROVIDER_PATHS" android:resource="@xml/geld_apk_paths" />\n        </provider>\n    </application>'
if 'GeldWidget' not in s:
    assert s.count('</application>')==1
    s=s.replace('</application>', rcv)
open(p,'w',encoding='utf-8').write(s)
print('Widget im Manifest angemeldet')
PY

# Vibration erlauben
sed -i 's#</manifest>#    <uses-permission android:name="android.permission.VIBRATE" />\n    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />\n    <uses-permission android:name="android.permission.SCHEDULE_EXACT_ALARM" />\n    <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />\n    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />\n</manifest>#' android/app/src/main/AndroidManifest.xml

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
